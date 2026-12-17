import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' show MediaStream;
import 'package:quickdesk_android/protocol/signaling/lan.dart';
import 'package:quickdesk_android/api/host_api.dart';
import 'package:quickdesk_android/api/signaling_api.dart';
import 'package:quickdesk_android/api/signaling_http.dart' show parseRetryAfter;
import 'package:quickdesk_android/host/host_controller.dart';
import 'package:quickdesk_android/host/host_credential_store.dart';
import 'package:quickdesk_android/host/host_presence.dart';
import 'package:quickdesk_android/host/input_injector.dart';
import 'package:quickdesk_android/host/screen_capture.dart';

class LifecycleStore extends HostCredentialStore {
  LifecycleStore() : super(signalingUrl: 'https://a.example');
  HostCredentials credentials = HostCredentials(deviceUuid: 'uuid');
  int saved = 0;
  Completer<void>? loadGate;
  @override
  Future<HostCredentials> load() async {
    await loadGate?.future;
    return credentials;
  }

  @override
  Future<void> saveProvision({
    required String deviceId,
    required String deviceSecret,
  }) async {
    saved++;
    credentials = HostCredentials(
      deviceUuid: 'uuid',
      deviceId: deviceId,
      deviceSecret: deviceSecret,
    );
  }
}

class LifecycleInput extends InputInjector {
  final gate = Completer<bool>();
  int checks = 0;
  @override
  Future<bool> isAccessibilityEnabled() {
    checks++;
    return gate.future;
  }
}

class LifecycleApi extends HostApi {
  LifecycleApi() : super('https://a.example');
  final provisionGate = Completer<HostProvisionResult>();
  final provisionStarted = Completer<void>();
  int calls = 0;
  @override
  Future<HostProvisionResult> provision({
    required String deviceUuid,
    String machineFingerprint = '',
    String os = 'Android',
    String osVersion = '',
    String appVersion = '',
  }) {
    calls++;
    provisionStarted.complete();
    return provisionGate.future;
  }
}

class LifecycleCapture extends ScreenCapture {
  int starts = 0;
  int stops = 0;
  @override
  Future<ScreenCaptureResult> start() async {
    starts++;
    throw StateError('Must not capture');
  }

  @override
  Future<void> stop() async {
    stops++;
  }
}

class _FakeStream extends Fake implements MediaStream {}

class _GrantedCapture extends LifecycleCapture {
  @override
  Future<ScreenCaptureResult> start() async {
    starts++;
    return ScreenCaptureResult(stream: _FakeStream(), width: 800, height: 600);
  }
}

class _TestApi extends HostApi {
  _TestApi() : super('wss://example.invalid');
  final requests = <String>[];
  final secondToken = Completer<void>();
  SignalingApiException? failure;
  bool healthyDatabase = true;
  Completer<void>? gate;

  @override
  Future<Map<String, dynamic>> requestJson(String method, String path,
      {Object? body,
      String? bearer,
      Duration timeout = const Duration(seconds: 10)}) async {
    requests.add(path);
    if (requests.where((p) => p.endsWith('/signal-tokens')).length == 2 &&
        !secondToken.isCompleted) {
      secondToken.complete();
    }
    if (path == '/health') {
      return {
        'status': 'ok',
        'components': {
          'postgres': healthyDatabase ? 'ok' : 'down',
          'redis': 'ok'
        },
      };
    }
    if (path == '/v1/ice-config') return {'ice_servers': []};
    await gate?.future;
    if (failure != null) throw failure!;
    return {'turn_config_version': 1, 'signal_token': 'ticket'};
  }
}

class _CloudFixture {
  _CloudFixture({this.random = 0.5});
  final double random;
  final api = _TestApi();
  final states = <bool>[];
  bool connected = false;
  int sessions = 0;
  int repairs = 0;
  bool repairFails = false;
  final credentials = HostCredentials(
    deviceUuid: 'uuid',
    deviceId: 'device',
    deviceSecret: 'secret',
    accessCode: '123456',
  );
  late final presence = HostPresence(
    api: api,
    random: () => random,
    credentials: () => credentials,
    connected: () => connected,
    connect: () async {
      sessions++;
      connected = true;
    },
    reprovision: () async {
      repairs++;
      if (repairFails) throw SignalingApiException(500, 'INTERNAL_ERROR', '');
      connected = false;
      api.failure = null;
    },
    onStatus: states.add,
    onFatal: (error) => fail('Unexpected termination: $error'),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Retry-After 解析秒数和 HTTP 日期，忽略错误响应头', () {
    expect(parseRetryAfter(429, '123'), const Duration(seconds: 123));
    expect(
        parseRetryAfter(503, 'Wed, 21 Oct 2015 07:28:00 GMT',
            now: DateTime.utc(2015, 10, 21, 7, 27)),
        const Duration(minutes: 1));
    expect(
        parseRetryAfter(503, 'Wed, 21 Oct 2015 07:28:00 GMT',
            now: DateTime.utc(2016)),
        isNull);
    expect(parseRetryAfter(503, 'bad date'), isNull);
    expect(parseRetryAfter(429, '-2'), isNull);
    expect(parseRetryAfter(404, '60'), isNull);
  });

  testWidgets('重试阶梯带抖动且自动等待时间上限 60 秒', (tester) async {
    for (final sample in [0.0, 0.5, 0.99]) {
      final cloud = _CloudFixture(random: sample);
      cloud.api.failure = SignalingApiException(500, 'INTERNAL_ERROR', '');
      await cloud.presence.start();
      var count = 1;
      for (final seconds in [2, 5, 10, 20, 30, 60, 60]) {
        final millis = (seconds * (900 + sample * 200)).round().clamp(0, 60000);
        await tester.pump(Duration(milliseconds: millis - 1));
        expect(cloud.api.requests, hasLength(count));
        await tester.pump(const Duration(milliseconds: 1));
        expect(cloud.api.requests, hasLength(++count));
      }
      cloud.presence.cancel();
    }
  });

  testWidgets('网络和前台唤醒合并为一次恢复，成功后回到正常心跳', (tester) async {
    final cloud = _CloudFixture();
    cloud.api.failure = SignalingApiException(503, 'SERVICE_UNAVAILABLE', '');
    await cloud.presence.start();
    cloud.api.failure = null;
    cloud.presence.wake();
    cloud.presence.wake();
    await tester.pump();
    expect(cloud.presence.online, isTrue);
    cloud.presence.wake();
    await tester.pump(const Duration(seconds: 29));
    expect(cloud.api.requests, hasLength(2));
    await tester.pump(const Duration(seconds: 1));
    expect(cloud.api.requests, hasLength(3));
    cloud.presence.cancel();
    cloud.presence.wake();
    await tester.pump(const Duration(minutes: 1));
    expect(cloud.api.requests, hasLength(3));
  });

  for (final status in [429, 503]) {
    testWidgets('$status 退避尊重服务端等待时间，唤醒和断线不能提前', (tester) async {
      final cloud = _CloudFixture();
      cloud.api.failure = SignalingApiException(status, 'UNAVAILABLE', '',
          retryAfter: const Duration(seconds: 90));
      await cloud.presence.start();
      cloud.api.failure = null;
      cloud.connected = false;
      cloud.presence.disconnected();
      cloud.presence.wake();
      await tester.pump(const Duration(seconds: 89));
      cloud.presence.wake();
      expect(cloud.api.requests, hasLength(1));
      await tester.pump(const Duration(seconds: 1));
      expect(cloud.api.requests, hasLength(2));
      expect(cloud.presence.online, isTrue);
      cloud.presence.cancel();
    });
  }
  testWidgets('立即心跳，短暂错误不更换身份，90 秒过期后再恢复', (tester) async {
    final cloud = _CloudFixture();
    await cloud.presence.start();
    expect(cloud.api.requests, ['/v1/devices/device/heartbeat']);
    expect(cloud.states, [true]);
    cloud.api.failure = SignalingApiException(503, 'PRESENCE_UNAVAILABLE', '');
    await tester.pump(const Duration(seconds: 89));
    expect(cloud.presence.online, isTrue);
    await tester.pump(const Duration(seconds: 1));
    expect(cloud.states.last, isFalse);
    cloud.api.failure = null;
    await tester.pump(const Duration(seconds: 30));
    expect(cloud.presence.online, isTrue);
    expect(cloud.sessions, 1);
    expect(cloud.repairs, 0);
    cloud.presence.cancel();
  });

  testWidgets('信令断开立即撤销在线状态，重连后必须重新心跳', (tester) async {
    final cloud = _CloudFixture();
    await cloud.presence.start();
    cloud.connected = false;
    cloud.presence.disconnected();
    expect(cloud.states.last, false);
    cloud.api.gate = Completer<void>();
    await tester.pump(const Duration(seconds: 2));
    expect(cloud.sessions, 2);
    expect(cloud.presence.online, isFalse);
    cloud.api.gate!.complete();
    await tester.pump();
    expect(cloud.presence.online, isTrue);
    cloud.presence.cancel();
  });

  testWidgets('旧服 404、代理空响应或 DB 未恢复均不触发注册', (tester) async {
    final cloud = _CloudFixture();
    cloud.api.failure = SignalingApiException(404, 'UNKNOWN', '');
    await cloud.presence.start();
    await tester.pump(const Duration(seconds: 2));
    expect(cloud.api.requests, isNot(contains('/health')));
    cloud.api.failure = SignalingApiException(404, 'DEVICE_NOT_FOUND', '');
    cloud.api.healthyDatabase = false;
    await tester.pump(const Duration(seconds: 15));
    expect(cloud.api.requests, contains('/health'));
    cloud.api.failure = null;
    cloud.api.healthyDatabase = true;
    await tester.pump(const Duration(seconds: 30));
    expect(cloud.presence.online, isTrue);
    expect(cloud.repairs, 0);
    cloud.presence.cancel();
  });

  for (final failure in [
    SignalingApiException(401, 'DEVICE_SECRET_INVALID', ''),
    SignalingApiException(404, 'DEVICE_NOT_FOUND', ''),
  ]) {
    testWidgets('二次确认 ${failure.code}，重注册 500 后可恢复', (tester) async {
      final cloud = _CloudFixture();
      cloud.api.failure = failure;
      cloud.repairFails = true;
      await cloud.presence.start();
      expect(cloud.repairs, 0);
      await tester.pump(const Duration(seconds: 2));
      expect(cloud.api.requests, [
        '/v1/devices/device/heartbeat',
        '/health',
        '/v1/devices/device/signal-tokens',
      ]);
      expect(cloud.repairs, 1);
      expect(cloud.presence.online, isFalse);
      cloud.repairFails = false;
      await tester.pump(const Duration(seconds: 15));
      expect(cloud.repairs, 2);
      expect(cloud.presence.online, isTrue);
      cloud.presence.cancel();
    });
  }

  testWidgets('停止后迟到的心跳不会恢复在线或重新启动计时器', (tester) async {
    final cloud = _CloudFixture();
    cloud.api.gate = Completer<void>();
    final pending = cloud.presence.start();
    await tester.pump();
    cloud.presence.cancel();
    cloud.api.gate!.complete();
    await pending;
    await tester.pump(const Duration(minutes: 5));
    expect(cloud.states, isEmpty);
    expect(cloud.api.requests, hasLength(1));
  });

  test('信令服务 503 复用已授权采集流，用户撤销后终止恢复', () async {
    final cloud = _CloudFixture();
    cloud.api.failure = SignalingApiException(503, 'SERVICE_UNAVAILABLE', '');
    final capture = _GrantedCapture();
    final store = LifecycleStore()..credentials = cloud.credentials;
    final controller = HostController(
      signalingUrl: cloud.api.signalingWsUrl,
      credentialStore: store,
      api: cloud.api,
      capture: capture,
      injector: LifecycleInput()..gate.complete(true),
    );
    final stages = <HostStage>[];
    final sub = controller.onStatus.listen((s) => stages.add(s.stage));
    await controller.start();
    await cloud.api.secondToken.future.timeout(const Duration(seconds: 6));
    expect(stages.last, HostStage.recovering);
    expect(cloud.api.requests.where((p) => p.endsWith('/signal-tokens')),
        hasLength(2));
    expect(capture.starts, 1);
    capture.onEnded!();
    await controller.stop();
    expect(stages.last, HostStage.error);
    expect(capture.stops, 1);
    expect(store.saved, 0);
    expect(cloud.api.requests.where((p) => p.endsWith('/signal-tokens')),
        hasLength(2));
    await sub.cancel();
    controller.dispose();
  });
  test(
      'local listener still requires permission and never provisions a cloud identity',
      () async {
    final input = LifecycleInput();
    final capture = LifecycleCapture();
    final api = LifecycleApi();
    final store = LifecycleStore()..loadGate = Completer<void>();
    final controller = HostController(
        signalingUrl: 'wss://example.invalid',
        credentialStore: store,
        api: api,
        injector: input,
        capture: capture);
    final ready = controller.start(local: LanEndpoint.parse('192.168.0.5'));
    input.gate.complete(false);
    await ready;
    expect(input.checks, 1);
    expect(api.calls, 0);
    expect(capture.starts, 0);
    await controller.stop();
    controller.dispose();
  });
  test(
    'stop during credential load cannot progress to permission or capture',
    () async {
      final store = LifecycleStore()..loadGate = Completer<void>();
      final input = LifecycleInput();
      final capture = LifecycleCapture();
      final api = LifecycleApi();
      final controller = HostController(
        signalingUrl: 'https://a.example',
        credentialStore: store,
        injector: input,
        capture: capture,
        api: api,
      );
      final start = controller.start();
      final stop = controller.stop();
      store.loadGate!.complete();
      await start;
      await stop;
      expect(input.checks, 0);
      expect(api.calls, 0);
      expect(capture.starts, 0);
      controller.dispose();
    },
  );
  test(
      'repeated start is coalesced and stop invalidates pending permission result',
      () async {
    final store = LifecycleStore();
    final input = LifecycleInput();
    final capture = LifecycleCapture();
    final api = LifecycleApi();
    final controller = HostController(
      signalingUrl: 'https://a.example',
      credentialStore: store,
      injector: input,
      capture: capture,
      api: api,
    );
    final start = controller.start();
    await Future<void>.delayed(Duration.zero);
    await controller.start();
    final stop = controller.stop();
    input.gate.complete(true);
    await start;
    await stop;
    expect(input.checks, 1);
    expect(api.calls, 0);
    expect(capture.starts, 0);
    controller.dispose();
  });
  test(
    'late provision secret is saved in original scope without restarting host',
    () async {
      final store = LifecycleStore();
      final input = LifecycleInput()..gate.complete(true);
      final capture = LifecycleCapture();
      final api = LifecycleApi();
      final controller = HostController(
        signalingUrl: 'https://a.example',
        credentialStore: store,
        injector: input,
        capture: capture,
        api: api,
      );
      final stages = <HostStage>[];
      final subscription = controller.onStatus.listen(
        (s) => stages.add(s.stage),
      );
      final start = controller.start();
      await api.provisionStarted.future;
      final stop = controller.stop();
      api.provisionGate.complete(
        HostProvisionResult(
          deviceId: '123',
          deviceSecret: 'secret',
          isNew: true,
        ),
      );
      await start;
      await stop;
      expect(store.saved, 1);
      expect(store.credentials.deviceSecret, 'secret');
      expect(capture.starts, 0);
      expect(stages, isNot(contains(HostStage.online)));
      await subscription.cancel();
      controller.dispose();
    },
  );
}
