import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/account/account_service.dart';
import 'package:quickdesk_android/protocol/session_access.dart';
import 'package:quickdesk_android/protocol/signaling/lan.dart';
import 'package:quickdesk_android/protocol/signaling/lan_pair.dart';
import 'package:quickdesk_android/protocol/signaling/websocket_transport.dart';

class FakeKey extends LanExchange {
  final bool host;
  FakeKey(this.host);
  @override
  Future<String> open() async => '04${(host ? '44' : '22') * 64}';
  @override
  Future<Uint8List> agree(String peer) async =>
      Uint8List.fromList(List.filled(32, 102));
  @override
  Future<void> close() async {}
}

class Vault implements AccountTokenStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String k) async => values[k];
  @override
  Future<void> write(String k, String value) async {
    values[k] = value;
  }

  @override
  Future<void> delete(String k) async {
    values.remove(k);
  }
}

void main() {
  test('pairing transcript matches independent SHA and HKDF vectors', () async {
    final commit = PairCommit('123456789', '11' * 16,
        await FakeKey(false).open(), '33' * 16, SessionRole.view, 7);
    expect(commit.digest,
        '4bcb10e48daf17a68a347a7fc5849c38480cc9775851d6f37918fd7e7acae285');
    final keys = commit.finish(
        await FakeKey(true).open(), '55' * 16, List.filled(32, 102));
    expect(keys.sas, '1C6D0B8CC8');
    expect(keys.id, '081d04fc3f2215138ec48723a10712fe');
    expect(keys.session, 'QDL1-ec380e235fd4186e05474a9aa69d24c6');
    expect(keys.secret,
        '4e7a62b40a4fb8dea4f7fd03ec6009b76bd315ed064ffe8f85b2c0bd61030cf2');
    expect(keys.derive('confirm'),
        'e7434fa85a595fab11e786bda88997d9ce435a6ada9091dc81ecae74aa0766fc');
  });
  group('two authorized loopback peers', () {
    late LanEndpoint address;
    late LanListener listener;
    late LocalTrustStore client, host;
    late Completer<void> disconnected;
    late Completer<bool> approval;
    late Completer<LanReview> prompt;
    const role = SessionRole.view;
    setUp(() async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      address = LanEndpoint.parse('127.0.0.1:${server.port}')!;
      await server.close();
      final storage = Vault();
      host = LocalTrustStore(host: true, storage: storage);
      client = LocalTrustStore(host: false, storage: storage);
      disconnected = Completer<void>();
      prompt = Completer<LanReview>();
      approval = Completer<bool>();
      listener = LanListener(
          endpoint: address,
          device: '123456789',
          code: newLanCode(),
          onMessage: (payload, id) {},
          onFailure: () => fail('listener failed'),
          onClose: (_) {
            if (!disconnected.isCompleted) disconnected.complete();
          },
          vault: host,
          exchange: () => FakeKey(true),
          review: (review) {
            prompt.complete(review);
            return approval.future;
          });
      await listener.start();
    });
    tearDown(() async {
      if (!approval.isCompleted) approval.complete(false);
      await listener.stop();
    });
    test(
        'closing after client confirmation cancels the outstanding host review',
        () async {
      final socket = await WebSocket.connect('${address.url}/v1/lan');
      final stream = StreamIterator(socket);
      Future<PairFrame> receive() async {
        expect(await stream.moveNext(), isTrue);
        return jsonDecode(stream.current as String) as PairFrame;
      }

      final hello = await receive();
      final commit = PairCommit('123456789', hello['nonce'],
          await FakeKey(false).open(), '33' * 16, role, 7);
      socket.add(jsonEncode(commit.request));
      final answer = await receive();
      final keys = commit.finish(
          answer['public_key'], answer['nonce'], List.filled(32, 102));
      socket.add(jsonEncode({
        'type': 'lan_reveal',
        'nonce': commit.clientNonce,
        'proof': keys.derive('client')
      }));
      expect((await receive())['type'], 'lan_review');
      final showing = await prompt.future;
      socket.add(
          jsonEncode({'type': 'lan_confirm', 'proof': keys.derive('confirm')}));
      unawaited(socket.close());
      await showing.ended.timeout(const Duration(seconds: 3));
      approval.complete(true);
      expect(await host.all(), isEmpty);
      await stream.cancel();
    });
    test('both confirmations required, one-time view access does not persist',
        () async {
      final reviewed = Completer<void>();
      final future = address.pair(role, 0, (review) async {
        expect(review.sas, (await prompt.future).sas);
        reviewed.complete();
        return true;
      }, vault: client, exchange: FakeKey(false));
      await reviewed.future;
      expect(await host.all(), isEmpty);
      approval.complete(true);
      final grant = await future;
      expect(grant.role, role);
      expect(grant.sessionCode, isNot(listener.code));
      expect(await client.all(), isEmpty);
      expect(await host.all(), isEmpty);
    });
    test('declining approval grants no durable access', () async {
      approval.complete(false);
      await expectLater(
          address.pair(role, 7, (_) async => true,
              vault: client, exchange: FakeKey(false)),
          throwsException);
      expect(await client.all(), isEmpty);
      expect(await host.all(), isEmpty);
    });
    test(
        'trust binds roles and expires without renewal, authenticated forget removes live routes',
        () async {
      approval.complete(true);
      final first = await address.pair(role, 7, (_) async => true,
          vault: client, exchange: FakeKey(false));
      final record = (await client.all()).single;
      final original = (await host.all()).single;
      expect(record.secret, original.secret);
      final next = await address.trusted(record, vault: client);
      expect(next.sessionCode, isNot(first.sessionCode));
      expect(record.expires, (await host.all()).single.expires);
      final transport = WebSocketTransport(
          signalingUrl: address.url, lan: address, onMessage: (xml, id) {});
      addTearDown(transport.disconnect);
      await transport.connect(
          deviceId: next.device,
          signalToken: next.token,
          clientId: next.client);
      expect(listener.route(next.client)?.role, role);
      expect(listener.route(next.client)?.code, next.sessionCode);
      expect(await address.forget(record, vault: client), isTrue);
      await disconnected.future;
      expect(listener.route(next.client), isNull);
      expect(await host.all(), isEmpty);
      expect(await client.all(), isEmpty);
      await expectLater(
          address.trusted(record, vault: client), throwsException);
    });
    test('changing the requested permission invalidates the trust proof',
        () async {
      approval.complete(true);
      await address.pair(role, 1, (_) async => true,
          vault: client, exchange: FakeKey(false));
      final record = (await client.all()).single;
      final forged = LocalTrust.from({...record.toJson(), 'role': 'control'});
      await expectLater(
          address.trusted(forged, vault: client), throwsException);
      expect((await host.all()).single.role, role);
    });
  });
}
