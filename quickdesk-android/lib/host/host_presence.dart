import 'dart:async';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' show ClientException;

import '../api/host_api.dart';
import '../api/signaling_api.dart';
import '../core/access_security.dart';
import '../protocol/signaling/websocket_transport.dart';
import 'host_credential_store.dart';

/// 一次用户启动对应一个实例。整个恢复流程串行执行，每次连接重新取令牌，
/// 只复用本次授权的采集流。局域网模式不创建此对象。
class HostPresence {
  HostPresence({
    required this.api,
    required this.credentials,
    required this.connected,
    required this.connect,
    required this.reprovision,
    required this.onStatus,
    required this.onFatal,
    double Function()? random,
  }) : _random = random ?? Random().nextDouble;

  final double Function() _random;
  final HostApi api;
  final HostCredentials Function() credentials;
  final bool Function() connected;
  final Future<void> Function() connect;
  final Future<void> Function() reprovision;
  final void Function(bool online) onStatus;
  final void Function(Object error) onFatal;

  Timer? _next;
  Timer? _cooldown;
  Timer? _lease;
  Future<void>? _inFlight;
  bool _stopped = false;
  int _failures = 0;
  String? _rejected;
  bool _repaired = false;

  bool get online => !_stopped && _lease?.isActive == true && connected();

  Future<void> start() => _run();

  void disconnected() {
    if (_stopped) return;
    _lease?.cancel();
    onStatus(false);
    if (_inFlight == null && _failures == 0) _retry();
  }

  /// 只提前唤醒待重试请求，不重复发送健康心跳，也不跳过身份复核间隔。
  void wake() {
    if (_stopped ||
        _failures == 0 ||
        _inFlight != null ||
        _cooldown?.isActive == true ||
        _rejected != null ||
        _next?.isActive != true) {
      return;
    }
    _next?.cancel();
    unawaited(_run());
  }

  void cancel() {
    _stopped = true;
    _next?.cancel();
    _cooldown?.cancel();
    _lease?.cancel();
  }

  Future<void> get settled => _inFlight ?? Future<void>.value();

  void _schedule(Duration delay) {
    if (_stopped) return;
    _next?.cancel();
    _next = Timer(delay, _run);
  }

  void _retry([SignalingApiException? failure]) {
    if (_stopped) return;
    const seconds = [2, 5, 10, 20, 30, 60];
    final base = seconds[min(_failures, seconds.length - 1)];
    // ±10% 抖动，客户端退避最多 60 秒。服务端明确要求的等待时间优先。
    final millis = min(60000, (base * (900 + 200 * _random())).round());
    var delay = Duration(milliseconds: millis);
    final floor = failure?.retryAfter;
    if (floor != null && floor > delay) delay = floor;
    _cooldown?.cancel();
    if (floor != null || failure?.statusCode == 429) {
      _cooldown = Timer(floor ?? delay, () => _cooldown = null);
    }
    _schedule(delay);
    _failures++;
  }

  Future<void> _run() {
    if (_stopped) return Future<void>.value();
    return _inFlight ??= _update().whenComplete(() => _inFlight = null);
  }

  static bool _identityError(Object error) =>
      error is SignalingApiException &&
      ((error.statusCode == 401 && error.code == 'DEVICE_SECRET_INVALID') ||
          (error.statusCode == 404 && error.code == 'DEVICE_NOT_FOUND'));

  // 明确的设备错误也需间隔退避、独立健康检查、再用另一设备接口复核。
  // 旧服两个接口共用鉴权中间件，单凭重复的 HTTP 状态不足以轮换密钥。
  Future<bool> _confirm(String code) async {
    final identity = credentials();
    if (!identity.isProvisioned || !secureSignaling(api.signalingWsUrl)) {
      return false;
    }
    if (!await api.healthy() || _stopped) return false;
    try {
      if (connected()) {
        await api.issueSignalToken(
          deviceId: identity.deviceId!,
          deviceSecret: identity.deviceSecret!,
        );
      } else {
        await api.heartbeat(
          deviceId: identity.deviceId!,
          deviceSecret: identity.deviceSecret!,
        );
      }
    } on SignalingApiException catch (e) {
      if (!_identityError(e)) rethrow;
      return !_stopped &&
          e.code == code &&
          credentials().deviceId == identity.deviceId &&
          credentials().deviceSecret == identity.deviceSecret;
    }
    return false;
  }

  Future<void> _update() async {
    try {
      final rejected = _rejected;
      _rejected = null;
      if (rejected != null && !_repaired && await _confirm(rejected)) {
        if (_stopped) return;
        await reprovision();
        _repaired = true;
      }
      if (_stopped) return;
      if (!connected()) await connect();
      if (_stopped) return;
      if (!connected()) {
        _retry();
        return;
      }
      final identity = credentials();
      final sent = Stopwatch()..start();
      await api.heartbeat(
        deviceId: identity.deviceId!,
        deviceSecret: identity.deviceSecret!,
      );
      if (_stopped) return;
      if (!connected()) {
        _retry();
        return;
      }
      _lease?.cancel();
      _lease = Timer(const Duration(seconds: 90) - sent.elapsed, () {
        if (!_stopped) onStatus(false);
      });
      if (_failures > 0) {
        developer.log('被控信令与心跳已恢复', name: 'QuickDesk');
      }
      _failures = 0;
      _repaired = false;
      onStatus(true);
      _schedule(const Duration(seconds: 30));
    } catch (e) {
      if (_stopped) return;
      if (_identityError(e)) {
        _rejected = (e as SignalingApiException).code;
        _lease?.cancel();
      } else if (!_temporary(e)) {
        cancel();
        onFatal(e);
        return;
      }
      if (_failures == 0) {
        final status =
            e is SignalingApiException ? e.statusCode : e.runtimeType;
        developer.log('被控连接异常，稍后重试 ($status)', name: 'QuickDesk');
      }
      if (!online) onStatus(false);
      _retry(e is SignalingApiException ? e : null);
    }
  }

  static bool _temporary(Object e) {
    if (e is SignalingApiException) {
      return e.statusCode >= 500 ||
          const {408, 429, 404}.contains(e.statusCode) ||
          e.code == 'INVALID_HEARTBEAT' ||
          e.code == 'NO_TOKEN';
    }
    return e is IOException ||
        e is TimeoutException ||
        e is ClientException ||
        e is SignalAuthFailure;
  }
}
