import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/protocol/signaling/websocket_transport.dart';
import 'package:quickdesk_android/protocol/server_grant.dart';
import 'package:quickdesk_android/protocol/session_access.dart';

void main() {
  const client = 'qdi_android_12345678';
  const jid = '123@quickdesk.local/chromoting_ftl_$client';
  final envelope = {'context': 'nonce', 'role': 'view', 'verifier': 'fe' * 32};

  test(
      'a host authenticates with separate v2 and invitation flags on its socket',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final frame = Completer<Map<String, dynamic>>();
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      socket.listen((raw) {
        frame.complete(jsonDecode(raw as String) as Map<String, dynamic>);
        socket.add('{"type":"auth_ok","invite_context":"fixture"}');
      });
    });
    final transport = WebSocketTransport(
        signalingUrl: 'ws://127.0.0.1:${server.port}',
        onMessage: (message, id) {},
        onGrant: (xml, id, grant) {});
    addTearDown(transport.disconnect);
    await transport.connect(
        deviceId: '123456789', signalToken: 'fixture', role: 'host');
    expect((await frame.future)['access_v2'], isTrue);
    expect((await frame.future)['invite_support'], isTrue);
  });
  test('the verifier is scoped to one authenticated socket and sender', () {
    expect(ServerGrant.parse('', client, envelope), isNull);
    expect(ServerGrant.parse('old', client, envelope), isNull);
    expect(ServerGrant.parse('nonce', 'ordinary', envelope), isNull);
    expect(ServerGrant.parse('nonce', client, {...envelope, 'role': 'file'}),
        isNull);
    expect(ServerGrant.parse('nonce', client, {...envelope, 'verifier': 'bad'}),
        isNull);
    final grant = ServerGrant.parse('nonce', client, envelope)!;
    expect(grant.consume('123', jid), List.filled(32, 254));
    expect(grant.consume('123', jid), isNull);
    final mismatch = ServerGrant.parse('nonce', client, envelope)!;
    expect(mismatch.consume('123', '${jid}X'), isNull);
    expect(mismatch.consume('123', jid), isNull);
  });
  test(
      'a view grant cannot become a controller through caps or a later role request',
      () {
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
