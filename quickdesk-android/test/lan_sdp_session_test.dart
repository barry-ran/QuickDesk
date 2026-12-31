import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/protocol/auth/spake2.dart';
import 'package:quickdesk_android/protocol/auth/spake2_authenticator.dart';
import 'package:quickdesk_android/protocol/client_session.dart';
import 'package:quickdesk_android/protocol/signaling/jingle.dart';
import 'package:quickdesk_android/protocol/signaling/lan.dart';
import 'package:quickdesk_android/protocol/signaling/sdp_signature.dart';
import 'package:shared_preferences/shared_preferences.dart';

const ipv4 = 'candidate:1 1 UDP 2122260223 192.168.1.10 5000 typ host';
const ipv6 = 'candidate:2 1 UDP 2122260223 ::1 5001 typ host';
const cleanSdp = 'v=0\r\nm=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\n'
    'a=mid:0\r\na=$ipv4\r\na=end-of-candidates\r\n';
final mixedSdp = cleanSdp.replaceFirst(
  'a=end-of-candidates',
  'a=$ipv6\r\na=end-of-candidates',
);

class _LoopbackHttpOverrides extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final previousOverrides = HttpOverrides.current;
  // Keep real loopback WebSocket signaling while mocking only WebRTC.
  HttpOverrides.global = _LoopbackHttpOverrides();
  tearDownAll(() => HttpOverrides.global = previousOverrides);

  for (final mixedOffer in [false, true]) {
    test(
      'LAN ${mixedOffer ? "mixed inbound offer" : "mixed second answer"}',
      () async {
        SharedPreferences.setMockInitialValues({});
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const channel = MethodChannel('FlutterWebRTC.Method');
        final local = <String>[];
        final remote = <String>[];
        final receivedCandidates = <String>[];
        var answers = 0;
        messenger.setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'createPeerConnection':
              expect(call.arguments['configuration']['iceServers'], isEmpty);
              return {'peerConnectionId': 'fixture'};
            case 'getSignalingState':
              return {'state': 'stable'};
            case 'setRemoteDescription':
              remote.add(call.arguments['description']['sdp'] as String);
              return null;
            case 'createAnswer':
              return {
                'type': 'answer',
                'sdp': ++answers == 2 && !mixedOffer ? mixedSdp : cleanSdp,
              };
            case 'setLocalDescription':
              local.add(call.arguments['description']['sdp'] as String);
              return null;
            case 'createDataChannel':
              return {'id': 1, 'flutterId': 'event-fixture', 'label': 'event'};
            case 'addCandidate':
              receivedCandidates.add(
                call.arguments['candidate']['candidate'] as String,
              );
              return null;
            default:
              return null;
          }
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        for (final name in [
          'FlutterWebRTC/peerConnectionEventfixture',
          'FlutterWebRTC/dataChannelEventfixtureevent-fixture',
        ]) {
          final events = MethodChannel(name);
          messenger.setMockMethodCallHandler(events, (_) async => null);
          addTearDown(() => messenger.setMockMethodCallHandler(events, null));
        }

        final port = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final address = LanEndpoint.parse('127.0.0.1:${port.port}')!;
        await port.close();
        const device = '123456789';
        final code = newLanCode();
        final messages = StreamController<JingleMessage>();
        final iterator = StreamIterator(messages.stream);
        final parser = JingleParser();
        final listener = LanListener(
          endpoint: address,
          device: device,
          code: code,
          onMessage: (xml, _) {
            final parsed = parser.parse(xml);
            if (parsed != null) messages.add(parsed);
          },
          onClose: (_) {},
          onFailure: () => fail('LAN listener failed'),
        );
        await listener.start();
        addTearDown(() async {
          await listener.stop();
          await iterator.cancel();
          unawaited(messages.close());
        });
        final grant = await address.authorize(code);
        final session = ClientSession(signalingUrl: address.url, lan: grant);
        addTearDown(() async {
          await session.disconnect();
          session.dispose();
        });
        Future<JingleMessage> nextWhere(
          bool Function(JingleMessage) matches,
        ) async {
          while (await iterator.moveNext().timeout(
                const Duration(seconds: 3),
              )) {
            if (matches(iterator.current)) return iterator.current;
          }
          throw StateError('signaling stream closed');
        }

        await session.connect(device, code, grant.token);
        final initiate = await nextWhere((m) => m.action == 'session-initiate');
        final hostJid = '$device@quickdesk.local/chromoting_ftl_quickdesk_host';
        final builder = JingleBuilder()
          ..localJid = hostJid
          ..remoteJid = initiate.from
          ..sessionId = initiate.sid;
        final auth = Spake2HostAuthenticator(
          hostJid,
          initiate.from,
          getSharedSecretHash(device, device + code),
          certificate: 'Y2VydA==',
        );
        auth.processMessage(initiate.authMessage!);
        listener.send(
          grant.client,
          builder.buildSessionAccept(null, auth.getNextMessage()),
        );
        final reply = await nextWhere((m) => m.action == 'session-info');
        auth.processMessage(reply.authMessage!);
        listener.send(
          grant.client,
          builder.buildSessionInfo(auth.getNextMessage()),
        );
        expect(auth.state, AuthState.accepted);
        void offer(String sdp, {String? signature}) => listener.send(
              grant.client,
              builder.buildTransportInfoSdp(
                sdp,
                'offer',
                signature: signature ?? signSdp(auth.authKey!, sdp, 'offer'),
              ),
            );
        for (var i = 0; i < 2; i++) {
          offer(i == 1 && mixedOffer ? mixedSdp : cleanSdp);
          final SdpInfo answer;
          try {
            answer = (await nextWhere((m) => m.sdp?.type == 'answer')).sdp!;
          } on TimeoutException {
            fail(
              'Answer ${i + 1} missing: state=${session.state}, '
              'reason=${session.failureReason}, '
              'remote=${remote.length}, local=${local.length}',
            );
          }
          expect(
            normalizeSdpForSignature(answer.sdp),
            normalizeSdpForSignature(cleanSdp),
          );
          expect(
            verifySdpSignature(
              auth.authKey!,
              answer.sdp,
              'answer',
              answer.signature,
            ),
            isTrue,
          );
          expect(localDescription(answer.sdp), isTrue);
        }
        expect(remote.map(normalizeSdpForSignature), [
          normalizeSdpForSignature(cleanSdp),
          normalizeSdpForSignature(cleanSdp),
        ]);
        expect(local, [cleanSdp, mixedOffer ? cleanSdp : mixedSdp]);
        // An unsupported trickle candidate remains ignored; the IPv4 candidate is delivered.
        for (final candidate in [ipv6, ipv4]) {
          listener.send(
            grant.client,
            builder.buildTransportInfo(
              IceCandidateInfo(
                candidate: candidate,
                sdpMid: '0',
                sdpMLineIndex: 0,
              ),
            ),
          );
        }
        // The next signed offer is processed only after both candidate frames.
        offer(cleanSdp);
        await nextWhere((m) => m.sdp?.type == 'answer');
        expect(receivedCandidates, [ipv4]);
        // A tampered offer must fail authentication before any filtering or application.
        final failed = session.onStateChange.firstWhere(
          (s) => s == SessionState.failed,
        );
        offer(mixedSdp, signature: signSdp(auth.authKey!, cleanSdp, 'offer'));
        await failed.timeout(const Duration(seconds: 3));
        expect(session.failureReason, 'AUTH_INVALID');
        expect(remote, hasLength(3));
      },
    );
  }
}
