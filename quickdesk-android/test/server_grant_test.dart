import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/protocol/server_grant.dart';
import 'package:quickdesk_android/protocol/session_access.dart';

void main() {
  const client = 'qdi_android_12345678';
  const jid = '123@quickdesk.local/chromoting_ftl_$client';
  final envelope = {'context': 'nonce', 'role': 'view', 'verifier': 'fe' * 32};

  test('the verifier is scoped to one authenticated socket and sender', () {
    expect(ServerGrant.parse('', client, envelope), isNull);
    expect(ServerGrant.parse('old', client, envelope), isNull);
    expect(ServerGrant.parse('nonce', 'ordinary', envelope), isNull);
    expect(ServerGrant.parse('nonce', client, {...envelope, 'role': 'file'}), isNull);
    expect(ServerGrant.parse('nonce', client, {...envelope, 'verifier': 'bad'}), isNull);
    final grant = ServerGrant.parse('nonce', client, envelope)!;
    expect(grant.consume('123', jid), List.filled(32, 254));
    expect(grant.consume('123', jid), isNull);
    final mismatch = ServerGrant.parse('nonce', client, envelope)!;
    expect(mismatch.consume('123', '${jid}X'), isNull);
    expect(mismatch.consume('123', jid), isNull);
  });
  test('a view grant cannot become a controller through caps or a later role request', () {
    final viewer = HostRole(ceiling: SessionRole.view);
    expect(viewer.configure('qd-session-role qd-role-control'), 'denied');
    expect(viewer.change('view'), 'view');
    expect(viewer.change('control'), 'denied');
    expect(viewer.input, isFalse);
    final legacy = HostRole(ceiling: SessionRole.view);
    expect(legacy.configure(''), 'denied');
    expect(legacy.input, isFalse);
    final normal = HostRole();
    normal.configure('');
    expect(normal.input, isTrue);
  });
}
