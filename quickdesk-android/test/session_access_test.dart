import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/protocol/session_access.dart';

void main() {
  test('view-only grants never leak input across old acknowledgements', () {
    final access = SessionAccess(SessionRole.view);
    access.hostCapabilities('qd-session-role fileTransfer');
    access.acknowledge('view');
    expect(access.files, isFalse);
    expect(access.input, isFalse);
    expect(access.request(SessionRole.control), isTrue);
    access.acknowledge('view');
    expect(access.input, isFalse);
    access.acknowledge('control');
    expect(access.input, isTrue);
    access.request(SessionRole.view);
    expect(access.input, isFalse);
    access.acknowledge('control');
    expect(access.input, isFalse);
  });
  test('file invitations never upgrade, even against a legacy host', () {
    final access = SessionAccess(SessionRole.file, locked: true);
    access.hostCapabilities('qd-session-role');
    access.acknowledge('file');
    expect(access.files, isTrue);
    expect(access.input, isFalse);
    expect(access.request(SessionRole.control), isFalse);
    access.hostCapabilities('');
    expect(access.denied, isTrue);
    expect(access.files, isFalse);
  });
  test('ordinary file sessions cannot switch to keyboard control', () {
    final access = SessionAccess(SessionRole.file)..hostCapabilities('qd-session-role');
    access.acknowledge('file');
    expect(access.files, isTrue);
    expect(access.input, isFalse);
    expect(access.request(SessionRole.control), isFalse);
  });
  test('one Android peer cannot enable input on another', () {
    final viewer = HostRole();
    final controller = HostRole();
    expect(viewer.configure('qd-session-role qd-role-view'), 'view');
    expect(controller.configure('qd-session-role qd-role-control'), 'control');
    expect(controller.input, isTrue);
    expect(viewer.input, isFalse);
    expect(viewer.change('file'), 'denied');
    expect(viewer.input, isFalse);
    expect(viewer.configure(''), isNull);
    expect(viewer.input, isFalse);
  });
}
