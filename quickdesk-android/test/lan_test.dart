import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/protocol/client_session.dart';
import 'package:quickdesk_android/protocol/signaling/lan.dart';
import 'package:quickdesk_android/protocol/signaling/socket_upgrade.dart';
import 'package:quickdesk_android/protocol/signaling/websocket_transport.dart';

void main() {
  test('LAN endpoint is private IPv4 only, without URL parts', () {
    for (final ip in [
      '10.0.0.1',
      '172.16.0.1',
      '172.31.2.3',
      '192.168.0.1',
      '127.0.0.1'
    ]) {
      expect(LanEndpoint.parse(ip)?.port, 53211);
    }
    for (final target in [
      '127.0.0.2',
      '8.8.8.8',
      '172.32.0.1',
      '10.0.0.1:0',
      'localhost',
      '10.0.0.1:65536',
      '192.168.0.1/path',
      '10.0.0.1:80',
      '10.0.0.1@host',
      '010.0.0.1',
      '::1'
    ]) {
      expect(LanEndpoint.parse(target), isNull, reason: target);
    }
    expect(
        localCandidate('candidate:1 1 UDP 0 10.0.0.1 25001 typ host'), isTrue);
    expect(localCandidate('candidate:1 1 UDP 0 10.0.0.1 25001 typ relay'),
        isFalse);
    expect(
        localDescription(
            'v=0\r\na=candidate:1 1 UDP 0 8.8.8.8 25101 typ host\r\n'),
        isFalse);
    expect(localCandidate('candidate:1 1 UDP 0 host.local 25101 typ host'),
        isFalse);
  });
  test('LAN SDP filters only disallowed candidates and keeps other fields', () {
    const allowed = 'a=candidate:1 1 UDP 0 192.168.1.2 5000 typ host';
    const head = 'v=0\r\na=ice-ufrag:fixture\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\n';
    const tail = 'a=mid:video\r\na=end-of-candidates\r\n';
    final rejected = [
      'a=candidate:2 1 UDP 0 ::1 5001 typ host',
      'a=candidate:3 1 UDP 0 2001:db8::1 5001 typ host',
      'a=candidate:4 1 UDP 0 8.8.8.8 5001 typ host',
      'a=candidate:5 1 UDP 0 test.local 5001 typ host',
      'a=candidate:6 1 UDP 0 192.168.1.2 5001 typ relay',
      'a=candidate:7 1 UDP 0 192.168.1.2 5001 typ srflx raddr 10.1.2.3 rport 9',
      'a=candidate:8 1 UDP 0 192.168.1.2 5001 typ host raddr 10.1.2.3',
      'a=candidate:malformed',
    ];
    final clean = '$head$allowed\r\n$tail';
    final mixed = '$head${rejected.join('\r\n')}\r\n$allowed\r\n$tail';
    expect(localDescription(mixed), isFalse);
    expect(filterLanSdp(mixed), clean);
    expect(localDescription(filterLanSdp(mixed)), isTrue);
    expect(filterLanSdp(clean), clean);
    final noCandidates = '$head$tail';
    expect(filterLanSdp('$head${rejected.join('\n')}\n$tail'), noCandidates);
    // Candidate-free initial SDP is passed through for trickle ICE.
    expect(filterLanSdp(noCandidates), noCandidates);
    expect(filterLanSdp(clean.replaceAll('\r\n', '\n')),
        clean.replaceAll('\r\n', '\n'));
  });
  test('signaling upgrade refuses redirects before any auth frame', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var calls = 0;
    server.listen((request) {
      ++calls;
      request.response.statusCode = 302;
      request.response.headers
          .set('Location', 'http://127.0.0.1:${server.port}/elsewhere');
      request.response.close();
    });
    await expectLater(
        openSignalingSocket('ws://127.0.0.1:${server.port}/v1/realtime/signal'),
        throwsFormatException);
    expect(calls, 1);
  });
  group('loopback-only signaling', () {
    late LanEndpoint address;
    late LanListener listener;
    late String code;
    late Completer<(String, String)> incoming;
    setUp(() async {
      final temp = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      address = LanEndpoint.parse('127.0.0.1:${temp.port}')!;
      await temp.close();
      code = newLanCode();
      incoming = Completer();
      listener = LanListener(
          endpoint: address,
          device: '123456789',
          code: code,
          onMessage: (xml, id) => incoming.complete((xml, id)),
          onClose: (_) {},
          onFailure: () => fail('listener failure'));
      await listener.start();
    });
    tearDown(() async {
      await listener.stop();
    });
    test('显式局域网授权不继承按设备 ID 连接的强制中继策略', () async {
      final grant = await address.authorize(code);
      final session = ClientSession(
          signalingUrl: address.url, lan: grant, relayOnly: true);
      addTearDown(session.dispose);
      expect(session.relayOnly, isFalse);
      expect(session.iceServers, isEmpty);
    });

    test('tokens are single-use and bind the actual sender on both routes',
        () async {
      final grant = await address.authorize(code);
      expect(grant.device, '123456789');
      final reply = Completer<String>();
      final transport = WebSocketTransport(
          signalingUrl: address.url,
          lan: address,
          onMessage: (xml, id) => reply.complete(xml));
      addTearDown(transport.disconnect);
      await transport.connect(
          deviceId: grant.device,
          signalToken: grant.token,
          clientId: grant.client);
      transport.send('<iq/>', targetClientId: 'spoof');
      expect(await incoming.future, ('<iq/>', grant.client));
      listener.send(grant.client, '<result/>');
      expect(await reply.future, '<result/>');
      final replay = await address.signal();
      replay.add(jsonEncode({
        'type': 'auth',
        'client_id': grant.client,
        'role': 'client',
        'signal_token': grant.token,
        'device_id': grant.device
      }));
      expect(await replay.isEmpty, isTrue);
    });
    test('wrong credential grants no signaling route', () async {
      await expectLater(address.authorize(newLanCode()), throwsFormatException);
      expect(incoming.isCompleted, isFalse);
    });
  });
}
