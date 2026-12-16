import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/account/invitation_page.dart';
import 'package:quickdesk_android/account/account_service.dart';
import 'package:quickdesk_android/api/signaling_api.dart';
import 'package:quickdesk_android/l10n/app_strings.dart';
import 'package:quickdesk_android/protocol/session_access.dart';

import 'device_service_test.dart' show FakeAccount;

void main() {
  const code = 'QDI1-0123456789abcdef0123456789';
  test('a temporary code must have a valid role and shape', () {
    expect(invitationGrant('normal', null), isNull);
    expect(invitationGrant(code, 'view'), SessionRole.view);
    expect(invitationGrant(code, 'file'), SessionRole.file);
    expect(() => invitationGrant(code, null), throwsA(isA<SignalingApiException>()));
    expect(() => invitationGrant('QDI1-abc', 'control'), throwsA(isA<SignalingApiException>()));
    final api = SignalingApi('wss://example.invalid')..inviteRole = SessionRole.view;
    expect(api.authorizedRole(SessionRole.control), SessionRole.view);
    api.inviteRole = SessionRole.file;
    expect(api.authorizedRole(SessionRole.control), SessionRole.file);
    api.inviteRole = SessionRole.control;
    expect(api.authorizedRole(SessionRole.view), SessionRole.view);
  });
  testWidgets('view by default, issue and revoke without retaining the code', (tester) async {
    final account = FakeAccount();
    var exists = false;
    final row = {'id': 'one', 'role': 'view', 'expires_at': '2030-02-02T12:00:00Z', 'remaining': 1, 'max_uses': 1};
    account.handler = (method, path, body) async {
      if (method == 'POST') {
        exists = true;
        return {...row, 'code': code};
      }
      if (method == 'DELETE') exists = false;
      return {'items': [if (exists) row]};
    };
    await tester.pumpWidget(MaterialApp(home: InvitationPage(account: account, device: '123456789')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(L10n.t('invite.create')));
    await tester.pumpAndSettle();
    expect(account.calls.first.$2, '/v1/me/devices/123456789/invitations');
    expect(account.calls[1].$3, {'role': 'view', 'expires_in': 300, 'max_uses': 1});
    expect(find.text(code), findsOneWidget);
    final revoke = find.text(L10n.t('invite.revoke'));
    await tester.ensureVisible(revoke);
    await tester.tap(revoke);
    await tester.pumpAndSettle();
    expect(account.calls.any((call) => call.$1 == 'DELETE' && call.$2.endsWith('/invitations/one')), isTrue);
    expect(find.text(code), findsNothing);
  });
  testWidgets('unsupported servers show an explanation', (tester) async {
    final account = FakeAccount();
    account.handler = (_, __, ___) async => throw const AccountException(404, 'NOT_FOUND', 'unsupported');
    await tester.pumpWidget(MaterialApp(home: InvitationPage(account: account, device: '123456789')));
    await tester.pumpAndSettle();
    expect(find.text(L10n.t('invite.unsupported')), findsOneWidget);
  });
}
