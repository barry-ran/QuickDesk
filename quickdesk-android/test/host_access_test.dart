import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/account/account_service.dart';
import 'package:quickdesk_android/api/device_access.dart';
import 'package:quickdesk_android/controller/host_access.dart';
import 'package:quickdesk_android/l10n/app_strings.dart';

Payload request({String role = 'control', int days = 7}) => {
      'id': 'a',
      'name': 'Assistant',
      'ip': '192.168.1.4',
      'role': role,
      'trust_days': days,
      'expires_at':
          DateTime.now().add(const Duration(minutes: 1)).toIso8601String()
    };

class Fixture extends DeviceAccess {
  Fixture() : super('wss://host.invalid', '123456789');
  bool enabled = true;
  int count = 0;
  int? approved;
  @override
  Future<AccessPolicy> policy(String secret,
      {String? password, bool? code, bool? requests}) async {
    if (code != null) enabled = code;
    return AccessPolicy.from({
      'password_set': false,
      'access_code_enabled': enabled,
      'allow_requests': true
    });
  }

  @override
  Future<List<Payload>> incoming(String secret) async {
    count++;
    return approved == null ? [request()] : [];
  }

  @override
  Future<void> decide(String secret, Payload row,
      {required bool allow, int days = 0}) async {
    approved = allow ? days : -1;
  }

  String? revoked;
  @override
  Future<List<Payload>> trusted(
      {String? secret, AccountService? account, String? revoke}) async {
    revoked = revoke;
    return revoke == null ? [request()] : [];
  }
}

void main() {
  setUp(() {
    L10n.locale = AppLocale.en;
  });
  testWidgets(
      'an incoming request needs explicit review and defaults to a single connection',
      (tester) async {
    final api = Fixture();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: HostAccessPanel(
      access: api,
      secret: 'fixture',
      online: true,
      onCodeEnabled: (_) {},
    ))));
    await tester.pumpAndSettle();
    expect(api.count, 1);
    expect(api.approved, isNull);
    await tester.tap(find.text('Review').first);
    await tester.pumpAndSettle();
    expect(find.text('192.168.1.4'), findsOneWidget);
    expect(find.text('This session only'), findsOneWidget);
    expect(api.approved, isNull);
    await tester.tap(find.text('Allow once'));
    await tester.pumpAndSettle();
    expect(api.approved, 0);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 4));
    expect(api.count, 1);
  });
  testWidgets('file access on an Android host cannot be granted',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: ApprovalDialog(row: request(role: 'file')))));
    expect(find.text('Allow once'), findsNothing);
    expect(find.text('Decline'), findsOneWidget);
    expect(find.text('This session only'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('revocation requires confirmation and reloads trust list',
      (tester) async {
    final api = Fixture();
    await tester.pumpWidget(
        MaterialApp(home: TrustedPage(access: api, secret: 'fixture')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Revoke'));
    await tester.pumpAndSettle();
    expect(api.revoked, isNull);
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(api.revoked, 'a');
    expect(find.text('No trusted devices yet.'), findsOneWidget);
  });
}
