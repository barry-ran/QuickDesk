import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/account/account_service.dart';
import 'package:quickdesk_android/controller/access_controls.dart';
import 'package:quickdesk_android/api/device_access.dart';
import 'package:quickdesk_android/api/signaling_api.dart';
import 'package:quickdesk_android/controller/connect_page.dart';
import 'package:quickdesk_android/core/app_settings.dart';
import 'package:quickdesk_android/l10n/app_strings.dart';
import 'package:quickdesk_android/protocol/session_access.dart';
import 'package:shared_preferences/shared_preferences.dart';

class Fixture extends DeviceAccess {
  Fixture() : super('wss://server.invalid', '123456789');
  int reads = 0, requests = 0, polls = 0, cancellations = 0;
  bool reject = false;
  SignalingApiException? failure;
  @override
  Future<AccessCapabilities> capabilities() async {
    ++reads;
    if (failure != null) throw failure!;
    if (reject) throw SignalingApiException(403, 'FORBIDDEN', '');
    return AccessCapabilities.from({
      'version': 2,
      'online': true,
      'host_supported': true,
      'password_set': true,
      'access_code_enabled': true,
      'allow_requests': true
    });
  }

  @override
  Future<DeviceTrust?> savedTrust() async => null;
  @override
  Future<PendingRequest> requestApproval(
      AccessCapabilities caps, SessionRole role, int days) async {
    requests++;
    return PendingRequest.from({
      'id': 'request',
      'poll_token': 'token',
      'expires_at':
          DateTime.now().add(const Duration(seconds: 60)).toIso8601String()
    }, role, days);
  }

  @override
  Future<void> cancel(PendingRequest pending) async {
    cancellations++;
  }

  @override
  Future<AccessTicket?> poll(PendingRequest pending,
      {bool Function()? active}) async {
    polls++;
    return null;
  }
}

void main() {
  setUp(() {
    L10n.locale = AppLocale.en;
    SharedPreferences.setMockInitialValues({});
  });
  Future<void> mount(
      WidgetTester tester, Fixture fixture, String target) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 720);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ConnectPage(accessFactory: (settings, device) => fixture))));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, target);
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
  }

  testWidgets('强制中继默认关闭，保存后重开仍显示原选择', (tester) async {
    Future<void> openSettings() async {
      await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: ConnectPage())));
      await tester.pumpAndSettle();
      await tester.tap(find.text(L10n.t('connect.serverSettings')));
      await tester.pumpAndSettle();
    }

    final toggle = find.byType(SwitchListTile);
    final save = find.text(L10n.t('account.save'));
    for (final value in [true, false]) {
      await openSettings();
      expect(tester.widget<SwitchListTile>(toggle).value, !value);
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect((await AppSettings.load()).relayOnly, !value);
      await tester.ensureVisible(save);
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect((await AppSettings.load()).relayOnly, value);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }
  });

  testWidgets(
      'LAN mode never looks up an ID or leaves credentials on a different target',
      (tester) async {
    final fixture = Fixture();
    await mount(tester, fixture, '192.168.0.42');
    expect(find.text('LAN code'), findsOneWidget);
    await tester.enterText(find.byType(TextField).at(1), 'secret');
    await tester.enterText(find.byType(TextField).first, '8.8.8.8');
    await tester.pumpAndSettle();
    expect(find.text('LAN code'), findsNothing);
    expect(fixture.reads, 0);
  });
  testWidgets('离线只提示一次，不自动重试连接', (tester) async {
    final fixture = Fixture()..failure = SignalingApiException(409, 'HOST_OFFLINE', '');
    await mount(tester, fixture, '123456789');
    await tester.pump(const Duration(minutes: 1));
    expect(fixture.reads, 1);
    expect(find.text(L10n.t('connect.errHostOffline')), findsOneWidget);
  });

  test('账号和访问码路径都区分服务不可用和设备离线', () {
    for (final locale in AppLocale.values) {
      L10n.locale = locale;
      expect(accessError(const AccountException(409, 'HOST_OFFLINE', '')),
          L10n.t('connect.errHostOffline'));
      expect(accessError(const AccountException(503, 'PRESENCE_UNAVAILABLE', '')),
          L10n.t('connect.unavailable'));
      expect(accessError(SignalingApiException(503, 'HOST_OFFLINE', '')),
          L10n.t('connect.unavailable'));
    }
  });

  testWidgets('denied capability does not show a legacy password field',
      (tester) async {
    final fixture = Fixture()..reject = true;
    await mount(tester, fixture, '123 456 789');
    expect(fixture.reads, 1);
    expect(find.text(L10n.t('access.credential')), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
  });
  testWidgets('approval defaults to this session and cancel stops all polling',
      (tester) async {
    final fixture = Fixture();
    await mount(tester, fixture, '123456789');
    await tester.tap(find
        .byWidgetPredicate((widget) => widget is DropdownButtonFormField)
        .first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ask for approval').last);
    await tester.pumpAndSettle();
    expect(find.text('This session only'), findsOneWidget);
    await tester.tap(find.text('Send request'));
    await tester.pumpAndSettle();
    expect(fixture.requests, 1);
    await tester.tap(find.text('Cancel'));
    await tester.pump(const Duration(seconds: 4));
    expect(fixture.cancellations, 1);
    expect(fixture.polls, 0);
  });
}
