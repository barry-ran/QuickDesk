import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/protocol/client_session.dart';

void main() {
  test('connection stages preserve a distinct timeout diagnosis', () {
    expect(sessionTimeoutCode(SessionState.connecting), 'SIGNAL_TIMEOUT');
    expect(sessionTimeoutCode(SessionState.initiating), 'SEND_TIMEOUT');
    expect(sessionTimeoutCode(SessionState.accepting), 'NO_RESPONSE');
    expect(sessionTimeoutCode(SessionState.authenticating), 'AUTH_TIMEOUT');
  });
}
