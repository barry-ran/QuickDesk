/// host_controller.dart - 被控端总控
///
/// 串起：设备注册(provision) → 访问码同步 → 屏幕采集 → 申请 host signal_token
/// → 连接信令监听(HostSession) → 心跳保活；并把收到的输入事件转交注入层。
///
/// 状态机对上层 UI 暴露 HostStatus 流。
library;

import 'dart:async';

import 'package:flutter/services.dart';

import '../api/host_api.dart';
import '../api/signaling_api.dart' show SignalingApiException, IceServerEntry;
import 'lan_storage.dart';
import '../protocol/signaling/lan.dart';
import '../protocol/signaling/lan_pair.dart';
import '../l10n/app_strings.dart';
import '../protocol/auth/spake2.dart' as spake2;
import '../protocol/host_session.dart';
import 'host_credential_store.dart';
import 'input_injector.dart';
import 'screen_capture.dart';

enum HostStage {
  idle,
  provisioning,
  needAccessibility, // 无障碍未开启，等待用户授权
  requestingCapture, // 等待屏幕采集授权
  connecting, // 连接信令
  online, // 已上线待命/被控中
  error,
}

class HostStatus {
  final HostStage stage;
  final String? deviceId;
  final String? accessCode;
  final String? lanAddress;
  final int peerCount;
  final List<ConnectedHostClient> clients;
  final String? message;

  HostStatus({
    required this.stage,
    this.deviceId,
    this.accessCode,
    this.lanAddress,
    this.peerCount = 0,
    this.clients = const [],
    this.message,
  });
}

class HostController {
  static const _identityChannel = MethodChannel('quickdesk/host_identity');

  final String signalingUrl;
  final String? apiKey;

  final HostCredentialStore? _providedStore;
  final HostApi? _providedApi;
  late final HostCredentialStore _store =
      _providedStore ??
      HostCredentialStore(signalingUrl: signalingUrl, apiKey: apiKey);
  final ScreenCapture _capture;
  final InputInjector _injector;
  late final HostApi _api =
      _providedApi ?? HostApi(signalingUrl, apiKey: apiKey);

  Future<void>? _starting;
  Future<void>? _stopping;
  int _generation = 0;
  bool _disposed = false;

  HostCredentials? _creds;
  LanEndpoint? _local;
  String? _localCode;
  bool _keepLocal = false;
  final _lanStorage = const LanStorage();
  Future<void>? _rotation;
  bool get rotateAfterLast => _creds?.rotateAfterLast == true;
  HostSession? _session;
  Timer? _heartbeatTimer;
  final List<StreamSubscription> _subs = [];

  final _statusCtrl = StreamController<HostStatus>.broadcast();
  Stream<HostStatus> get onStatus => _statusCtrl.stream;

  HostStage _stage = HostStage.idle;
  int _peerCount = 0;
  bool _updatingAccessCode = false;

  HostController({
    required this.signalingUrl,
    this.apiKey,
    HostCredentialStore? credentialStore,
    HostApi? api,
    ScreenCapture? capture,
    InputInjector? injector,
  }) : _providedStore = credentialStore,
       _providedApi = api,
       _capture = capture ?? ScreenCapture(),
       _injector = injector ?? InputInjector();

  String? get deviceId => _creds?.deviceId;
  String? get managementSecret => _local == null ? _creds?.deviceSecret : null;
  String? get accessCode => _creds?.accessCode;

  Future<HostCredentials> loadCredentials() async {
    _creds = await _store.load();
    return _creds!;
  }

  /// 启动被控：完整流程。调用前应确保无障碍已开启（否则会停在 needAccessibility）。
  Future<void> revokeLocal(String id) async {
    final session = _session;
    if (_local != null && session != null) {
      await session.revokeLocal(id);
    } else {
      await const LocalTrustStore(host:true).remove(id);
    }
  }

  Future<void> start({LanEndpoint? local, bool keepLocal = false,ReviewLocal? review}) async {
    if (_disposed ||
        _starting != null ||
        _stopping != null ||
        _session != null ||
        _updatingAccessCode) {
      return;
    }
    final generation = ++_generation;
    _local = local;
    _keepLocal = keepLocal;
    _localCode = null;
    final work = _start(generation,review);
    _starting = work;
    try {
      await work;
    } finally {
      _starting = null;
    }
  }

  void _check(int generation) {
    if (_disposed || generation != _generation) throw const _HostCancelled();
  }

  Future<void> _start(int generation,ReviewLocal? review) async {
    try {
      final local = _local;
      if (local == null) _creds = await _store.load();
      _check(generation);

      // 0. 无障碍开关检查（输入注入前提）
      _emit(HostStage.requestingCapture, message: L10n.t('host.msgCheckA11y'));
      final a11y = await _injector.isAccessibilityEnabled();
      _check(generation);
      if (!a11y) {
        _emit(HostStage.needAccessibility, message: L10n.t('host.msgNeedA11y'));
        return;
      }

      // 1. 设备注册（幂等：已注册则复用本地凭据）
      if (local == null && !_creds!.isProvisioned) {
        _emit(HostStage.provisioning, message: L10n.t('host.msgProvisioning'));
        final result = await _api.provision(deviceUuid: _creds!.deviceUuid);
        // Persist the one-time secret even if stop was requested in flight.
        await _store.saveProvision(
          deviceId: result.deviceId,
          deviceSecret: result.deviceSecret,
        );
        _check(generation);
        _creds = await _store.load();
        _check(generation);
      }

      // 2. 访问码（无则生成并上报）
      var accessCode = local == null
          ? (_creds!.rotationPending ? null : _creds!.accessCode)
          : await _lanStorage.code(keep:_keepLocal);
      _check(generation);
      if (accessCode == null || accessCode.isEmpty) {
        accessCode = HostCredentialStore.generateAccessCode(previous: _creds?.accessCode);
        await _api.setAccessCode(
          deviceId: _creds!.deviceId!,
          deviceSecret: _creds!.deviceSecret!,
          accessCode: accessCode,
        );
        await _store.saveAccessCode(accessCode);
        _creds = await _store.load();
        _check(generation);
      }

      // 3. 屏幕采集授权
      _emit(
        HostStage.requestingCapture,
        message: L10n.t('host.msgRequestCapture'),
      );
      // 旋转/分辨率变化 → 更新会话屏幕尺寸并向所有客户端重发 VideoLayout
      _capture.onSizeChanged = (w, h) => _session?.updateScreenSize(w, h);
      final capture = await _capture.start();
      _check(generation);

      // 4. ICE 配置 + host signal_token
      _emit(HostStage.connecting, message: L10n.t('host.msgConnecting'));
      final iceServers = local != null ? const <IceServerEntry>[] : await _api.getIceServers(
        deviceSecret: _creds!.deviceSecret!,
      );
      _check(generation);
      final signalToken = local != null ? '' : await _api.issueSignalToken(
        deviceId: _creds!.deviceId!,
        deviceSecret: _creds!.deviceSecret!,
      );

      _check(generation);

      // 5. Host 身份证书 + SPAKE2 共享密钥哈希。
      final hostCertificate = await _identityChannel.invokeMethod<String>(
        'getCertificate',
      );
      _check(generation);
      if (hostCertificate == null || hostCertificate.isEmpty) {
        throw StateError('Android host certificate is unavailable');
      }
      final deviceId = local != null ? await _lanStorage.device() : _creds!.deviceId!;
      _check(generation);
      final sharedSecretHash = spake2.getSharedSecretHash(
        deviceId,
        deviceId + accessCode,
      );

      // 6. 建立 HostSession
      final session = HostSession(
        signalingUrl: local?.url ?? signalingUrl,
        deviceId: deviceId,
        sharedSecretHash: sharedSecretHash,
        hostCertificate: hostCertificate,
        screenStreamProvider: () => capture.stream,
        screenWidth: capture.width,
        screenHeight: capture.height,
        iceServers: iceServers,
        capabilities: '',
        onInput: (event) => _injector.inject(event),
      );
      _session = session;

      _subs.add(
        session.onPeerCountChange.listen((n) {
          if (_disposed ||
              generation != _generation ||
              !identical(_session, session)) {
            return;
          }
          final left = _peerCount > 0 && n == 0;
          _peerCount = n;
          if (left && local == null && rotateAfterLast && _rotation == null) {
            session.pauseAccessCode();
            _rotation = _rotateLive(session,generation).whenComplete(() => _rotation = null);
          }
          _emit(HostStage.online);
        }),
      );
      _subs.add(
        session.onStateChange.listen((s) {
          if (_disposed ||
              generation != _generation ||
              !identical(_session, session)) {
            return;
          }
          if (s == HostSessionState.failed) {
            _emit(HostStage.error, message: L10n.t('host.msgSignalDropped'));
            unawaited(stop());
          }
        }),
      );

      if (local == null) {
        await session.listen(signalToken);
      } else {
        await session.listenLocal(local, accessCode,review:review);
        _localCode = accessCode;
      }
      _check(generation);

      // 7. 心跳保活
      if (local == null) _startHeartbeat();
      _emit(HostStage.online, message: L10n.t(local == null ? 'host.msgOnline' : 'access.lanWaiting'));
    } on _HostCancelled {
      // stop() waits for startup to settle, then releases capture/session.
      return;
    } on SignalingApiException catch (e) {
      if (generation != _generation || _disposed) {
        return;
      }
      _emit(
        HostStage.error,
        message: L10n.t('host.msgServerError', {'code': e.code}),
      );
      await _cleanup();
    } catch (e) {
      if (generation != _generation || _disposed) {
        return;
      }
      _emit(
        HostStage.error,
        message: _local == null ? L10n.t('host.msgStartFailed', {'e': 'HOST_START_FAILED'})
            : L10n.t('access.lanBusy'),
      );
      await _cleanup();
    }
  }

  Future<void> disconnectClient(
    String clientId, {
    DateTime? connectedAt,
  }) async {
    await _session?.disconnectClient(clientId, connectedAt: connectedAt);
  }

  Future<void> setRotation(bool enabled) async {
    if (_disposed || _local != null || _creds == null) return;
    await _store.setRotation(enabled);
    _creds = await _store.load();
  }

  Future<void> _rotateLive(HostSession session, int generation) async {
    try {
      await _store.markRotationPending();
      _creds = await _store.load();
      await _changeCode();
      if (_disposed || generation != _generation || session != _session) return;
      final id = _creds!.deviceId!;
      final code = _creds!.accessCode!;
      session.replaceCode(code, spake2.getSharedSecretHash(id,id+code));
      _emit(HostStage.online,message:L10n.t('access.rotated'));
    } catch (_) {
      if (_disposed || generation != _generation || session != _session) return;
      // The remote write may have succeeded even if the response was lost.
      // Do not admit either secret until the next successful synchronization.
      _emit(HostStage.online,message:L10n.t('access.rotateError'));
    }
  }

  Future<void> _changeCode() async {
    final code = HostCredentialStore.generateAccessCode(previous: _creds?.accessCode);
    await _api.setAccessCode(
      deviceId: _creds!.deviceId!,
      deviceSecret: _creds!.deviceSecret!,
      accessCode: code,
    );
    await _store.saveAccessCode(code);
    _creds = await _store.load();
  }

  Future<void> changeLocalCode() async {
    final session = _session;
    if (_local == null || session == null || _stage != HostStage.online) return;
    final code = await _lanStorage.code(keep:_keepLocal,rotate:true);
    if (_disposed || _session != session || _local == null) return;
    session.replaceCode(code, spake2.getSharedSecretHash(session.deviceId,session.deviceId+code));
    _localCode = code;
    _emit(HostStage.online);
  }

  /// 用户手动重设访问码
  Future<void> regenerateAccessCode() async {
    if (_disposed || _starting != null || _stopping != null) return;
    final generation = _generation;
    if (_stage != HostStage.idle && _stage != HostStage.error) {
      throw StateError('Stop hosting before changing the access code');
    }
    if (_session != null) throw StateError('Host session is still active');
    if (_creds == null || !_creds!.isProvisioned) return;
    if (_updatingAccessCode) return;
    _updatingAccessCode = true;
    try {
      await _changeCode();
      if (!_disposed && generation == _generation) _emit(_stage);
    } finally {
      _updatingAccessCode = false;
    }
  }

  void _startHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 30), (_) async {
      if (_creds == null || !_creds!.isProvisioned) {
        return;
      }
      try {
        await _api.heartbeat(
          deviceId: _creds!.deviceId!,
          deviceSecret: _creds!.deviceSecret!,
        );
      } catch (_) {
        // 单次心跳失败忽略；连接状态由信令 WS 反映
      }
    });
  }

  Future<void> stop() {
    ++_generation;
    return _stopping ??= _stop().whenComplete(() => _stopping = null);
  }

  Future<void> _stop() async {
    await _starting;
    await _cleanup();
  }

  Future<void> _cleanup() async {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    final needsRotation = _local == null && _peerCount>0 && rotateAfterLast;
    await _session?.stop();
    _session?.dispose();
    _session = null;
    await _capture.stop();
    await _rotation;
    if (needsRotation) {
      try {
        await _store.markRotationPending();
        _creds = await _store.load();
      } catch (_) {
        _emit(HostStage.error,message:L10n.t('access.rotateError'));
      }
    }
    _peerCount = 0;
    _local = null;
    _localCode = null;
    if (_stage != HostStage.error) {
      _emit(HostStage.idle);
    }
  }

  Future<void> openAccessibilitySettings() =>
      _injector.openAccessibilitySettings();

  void _emit(HostStage stage, {String? message}) {
    _stage = stage;
    if (_disposed || _statusCtrl.isClosed) {
      return;
    }
    _statusCtrl.add(
      HostStatus(
        stage: stage,
        lanAddress: _local?.address,
        deviceId: _local == null ? _creds?.deviceId : null,
        accessCode: _local == null
            ? (_creds?.rotationPending == true ? null : _creds?.accessCode)
            : stage == HostStage.online ? _localCode : null,
        peerCount: _peerCount,
        clients: _session?.connectedClients ?? const [],
        message: message,
      ),
    );
  }

  void dispose() {
    _disposed = true;
    unawaited(stop().whenComplete(_statusCtrl.close));
  }
}

class _HostCancelled implements Exception {
  const _HostCancelled();
}
