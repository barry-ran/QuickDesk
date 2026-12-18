import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:quickdesk_android/account/device_service.dart';
import 'package:quickdesk_android/core/app_settings.dart';
import 'package:quickdesk_android/account/account_page.dart';
import 'package:quickdesk_android/account/account_service.dart';
import 'package:quickdesk_android/l10n/app_strings.dart';
import 'package:quickdesk_android/protocol/session_access.dart';

import 'device_access_test.dart' show FakeAccess, caps, expiry, grant, trust;
import 'device_service_test.dart' show FakeAccount, FakeSocket;

class _PresenceAccount extends FakeAccount {
  @override
  Future<void> initialize() async {}
}

class _Account extends AccountService {
  _Account({String server = 'https://example.test'}) : super(signalingUrl: server) {
    registerEnabled = true;
    featuresLoaded = true;
  }
  bool signedIn = false;
  @override
  bool get isLoggedIn => signedIn;
  @override
  Map<String, dynamic> get user => {'id': 42};
  @override
  String get username => 'alice';
  @override
  Future<void> initialize() async {}
  int loginCalls = 0;
  int registerCalls = 0;
  Completer<void>? pending;
  @override
  Future<void> login(String identifier, String password) async {
    loginCalls++;
    await pending?.future;
  }

  @override
  Future<void> register({
    required String username,
    required String password,
    String phone = '',
    String email = '',
    String smsCode = '',
  }) async {
    registerCalls++;
  }
}

class _Devices extends DeviceService {
  _Devices(super.account);
  int edits = 0;
  @override
  final List<Map<String, dynamic>> favorites = [];
  @override
  List<Map<String, dynamic>> get devices => [
    {
      'device_id': '123',
      'device_name': 'Office',
      'online': true,
      'logged_in': false,
    },
  ];
  @override
  void start() {}
  @override
  Future<void> refresh() async {}
  @override
  Future<void> setRemark(String id, String remark) async {
    edits++;
  }
}

void main() {
  setUp(() {
    L10n.locale = AppLocale.en;
    SharedPreferences.setMockInitialValues({});
  });
  Future<void> mount(
    WidgetTester tester,
    _Account account, {
    Future<void> Function()? onAuthenticated,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: AccountLoginForm(
              account: account,
              onAuthenticated: onAuthenticated ?? () async {},
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('validation, repeated submit, failed login and retry', (
    tester,
  ) async {
    final account = _Account();
    addTearDown(account.dispose);
    await mount(tester, account);
    await tester.tap(find.byKey(const Key('account-submit')));
    await tester.pump();
    expect(account.loginCalls, 0);
    await tester.enterText(find.byKey(const Key('account-username')), 'alice');
    await tester.enterText(
      find.byKey(const Key('account-password')),
      'wrongpass',
    );
    account.pending = Completer<void>();
    await tester.tap(find.byKey(const Key('account-submit')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('account-submit')));
    expect(account.loginCalls, 1);
    account.pending!.completeError(
      const AccountException(401, 'INVALID_CREDENTIALS', 'Invalid credentials'),
    );
    await tester.pumpAndSettle();
    expect(find.text('Invalid username or password'), findsOneWidget);
    account.pending = null;
    await tester.tap(find.byKey(const Key('account-submit')));
    await tester.pumpAndSettle();
    expect(account.loginCalls, 2);
    expect(
      tester
          .widget<TextFormField>(find.byKey(const Key('account-password')))
          .controller!
          .text,
      isEmpty,
    );
  });

  testWidgets(
    'registration requires password, permits Unicode and feature gates SMS',
    (tester) async {
      final account = _Account();
      addTearDown(account.dispose);
      await mount(tester, account);
      expect(find.text('SMS sign-in'), findsNothing);
      await tester.tap(find.text('Register'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('account-username')),
        'alice',
      );
      await tester.enterText(find.byKey(const Key('account-password')), '');
      await tester.ensureVisible(find.byKey(const Key('account-submit')));
      await tester.tap(find.byKey(const Key('account-submit')));
      await tester.pump();
      expect(account.registerCalls, 0);
      await tester.enterText(
        find.byKey(const Key('account-password')),
        '中文密码123',
      );
      await tester.ensureVisible(find.byKey(const Key('account-submit')));
      await tester.tap(find.byKey(const Key('account-submit')));
      await tester.pumpAndSettle();
      expect(account.registerCalls, 1);
    },
  );

  testWidgets('narrow large-text form remains scrollable without overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final account = _Account()..smsEnabled = true;
    addTearDown(account.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: Scaffold(
            body: SingleChildScrollView(
              child: AccountLoginForm(
                account: account,
                onAuthenticated: () async {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.ensureVisible(find.text('Register'));
    await tester.tap(find.text('Register'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('account-submit')));
    expect(tester.takeException(), isNull);
  });
  Future<void> withDeviceList(
    WidgetTester tester,
    DateTime Function() now,
    Future<void> Function(FakeAccount account) check,
  ) async {
    final account = _PresenceAccount();
    final socket = FakeSocket();
    final devices = DeviceService(
      account,
      now: now,
      connector: (_) async => socket,
    );
    account.handler = (method, path, body) async => {
      'items': [
        if (path.startsWith('/v1/me/devices'))
          {'device_id': '123', 'online': true, 'logged_in': true},
      ],
    };
    final lifecycle = tester.binding.handleAppLifecycleStateChanged;
    lifecycle(AppLifecycleState.resumed);
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: AccountPage(account: account, devices: devices)),
        ),
      );
      await tester.pumpAndSettle();
      socket.frame('bootstrap_done', 1, {});
      await tester.pumpAndSettle();
      expect(find.text('Online'), findsOneWidget);
      account.calls.clear();
      await check(account);
    } finally {
      lifecycle(AppLifecycleState.resumed);
      await tester.pumpWidget(const SizedBox.shrink());
      devices.dispose();
      account.dispose();
      unawaited(socket.controller.close());
    }
  }

  testWidgets('分屏失焦不暂停校准，短暂焦点切换不推迟原有周期', (tester) async {
    final lifecycle = tester.binding.handleAppLifecycleStateChanged;
    await withDeviceList(tester, tester.binding.clock.now, (account) async {
      await tester.pump(const Duration(seconds: 10));
      lifecycle(AppLifecycleState.inactive);
      await tester.pump(const Duration(seconds: 10));
      lifecycle(AppLifecycleState.resumed);
      expect(account.calls, isEmpty);
      lifecycle(AppLifecycleState.inactive);
      await tester.pump(const Duration(seconds: 40));
      expect(account.calls, hasLength(1));
      expect(account.calls.single.$2, '/v1/me/devices?access_v2=1');
      await tester.pump(const Duration(minutes: 1));
      expect(account.calls, hasLength(2));
    });
  });

  testWidgets('后台暂停校准，重新可见时查验过期状态，失败时不显示旧在线状态', (tester) async {
    final lifecycle = tester.binding.handleAppLifecycleStateChanged;
    var now = DateTime.utc(2026);
    await withDeviceList(tester, () => now, (account) async {
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.hidden);
      lifecycle(AppLifecycleState.paused);
      await tester.pump(const Duration(minutes: 1));
      expect(account.calls, isEmpty);
      // 模拟系统休眠后时钟已前进，但 Dart 定时器尚未触发过期回调。
      now = now.add(const Duration(minutes: 3));
      account.handler = (method, path, body) async {
        throw const AccountException(503, 'PRESENCE_UNAVAILABLE', '');
      };
      lifecycle(AppLifecycleState.hidden);
      lifecycle(AppLifecycleState.inactive);
      await tester.pumpAndSettle();
      expect(account.calls, hasLength(1));
      expect(find.text('Status unknown'), findsOneWidget);
      expect(find.text('Offline'), findsNothing);
      final connect = tester.widget<TextButton>(
        find.widgetWithText(TextButton, 'Connect'),
      );
      expect(connect.onPressed, isNull);
    });
  });

  testWidgets('云收藏已有仅观看授权时，点击控制不使用收藏里原有的访问码', (tester) async {
    const server = 'wss://example.test';
    SharedPreferences.setMockInitialValues({'signaling_url': server});
    FlutterSecureStorage.setMockInitialValues({});
    final account = _Account(server: server)..signedIn = true;
    final devices = _Devices(account);
    addTearDown(account.dispose);
    addTearDown(devices.dispose);
    final api = FakeAccess(account: account, vault: const SecureAccountTokenStore())
      ..response = {'id': 'req', 'poll_token': 'poll', 'expires_at': expiry};
    final request = await api.requestApproval(caps, SessionRole.view, 7);
    api.response = {...grant, 'status': 'approved', 'trust': trust};
    await api.poll(request);
    devices.favorites.add({
      'device_id': api.device,
      'device_name': 'Shared desktop',
      'access_password': 'saved-code',
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 1400);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: AccountPage(account: account, devices: devices)),
    ));
    await tester.pumpAndSettle();
    final paths = <String>[];
    await http.runWithClient(() async {
      await tester.tap(find.widgetWithText(TextButton, 'Connect').last);
      await tester.pumpAndSettle();
    }, () => MockClient((request) async {
      paths.add(request.url.path);
      return http.Response('{}', 403);
    }));
    expect(paths, isEmpty);
    expect(find.text(L10n.t('access.grantedOnly', {'role': 'View only'})),
        findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(await api.savedTrust(), isNotNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('cancel and server switch discard pending device edits', (
    tester,
  ) async {
    final account = _Account()..signedIn = true;
    final devices = _Devices(account);
    addTearDown(account.dispose);
    addTearDown(devices.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AccountPage(account: account, devices: devices),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final connect = tester.widget<TextButton>(
      find.widgetWithText(TextButton, 'Connect'),
    );
    expect(connect.onPressed, isNull); // online is not the same as logged in
    await tester.ensureVisible(find.text('Edit label'));
    await tester.tap(find.text('Edit label'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(devices.edits, 0);
    await tester.ensureVisible(find.text('Edit label'));
    await tester.tap(find.text('Edit label'));
    await tester.pumpAndSettle();
    await AppSettings.save(
      signalingUrl: 'https://another.example.test',
      apiKey: '',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(devices.edits, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
