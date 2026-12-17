import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quickdesk_android/api/host_api.dart';
import 'package:quickdesk_android/api/signaling_api.dart';
import 'package:quickdesk_android/protocol/client_session.dart';
import 'package:quickdesk_android/protocol/peer/candidates.dart';
import 'package:quickdesk_android/protocol/peer/peer_connection.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const server = 'wss://fixture.invalid';
  const auth = {'username': 'fixture-user', 'credential': 'fixture-key'};

  test('主控和被控逐项过滤 ICE 地址并保留动态凭据', () async {
    const routes = [
      'turn:192.0.2.1:3478?transport=udp',
      'turn:[2001:db8::1]?transport=tcp',
      'turns:relay.invalid:443?transport=tcp',
    ];
    final entries = [
      null,
      {'urls': 42},
      {'urls': []},
      {'urls': 'stun:stun.invalid'},
      {
        ...auth,
        'urls': [
          routes.first,
          null,
          {},
          'turn:host:0',
          routes[1],
          'turn:[1:2:3]',
          'turn:host:65536',
          'turns:host?transport=udp',
          'turn:host?transport=quic',
          'turn:bad@host',
          'turn:host?transport=udp?transport=tcp',
          'turn:999.2.3.4',
          'https://bad.invalid',
          'TURNS:relay.invalid:443?TRANSPORT=TCP',
        ],
      },
      {...auth, 'urls': 'turns:backup.invalid'},
    ];
    await http.runWithClient(() async {
      final client = await SignalingApi(server).getIceServers();
      final host = await HostApi(server).getIceServers(deviceSecret: 'fixture');
      for (final servers in [client, host]) {
        expect(servers.map((e) => e.toRtcConfig()).toList(), [
          {
            'urls': ['stun:stun.invalid']
          },
          {...auth, 'urls': routes},
          {
            ...auth,
            'urls': ['turns:backup.invalid']
          },
        ]);
      }
    },
        () => MockClient((request) async {
              expect(request.url.path, '/v1/ice-config');
              final key = request.headers.containsKey('authorization')
                  ? 'ice_servers'
                  : 'iceServers';
              return http.Response(jsonEncode({key: entries}), 200);
            }));
  });

  test('缺失或无效的凭据只影响 TURN，不丢弃同组 STUN', () {
    final mixed = IceServerEntry.parse({
      'urls': ['turn:relay.invalid', 'stun:[::1]'],
    });
    expect(mixed?.toRtcConfig(), {
      'urls': ['stun:[::1]']
    });
    for (final invalid in [
      {...auth, 'username': '码' * 170},
      {...auth, 'credential': 123},
      {...auth, 'credential': ' '},
    ]) {
      expect(IceServerEntry.parse({...invalid, 'urls': 'turn:host'}), isNull);
    }
    expect(IceServerEntry.parse({'urls': 'stun:host?transport=tcp'}), isNull);
  });

  test('强制中继时缺少合规 TURN 配置会在连接信令前失败', () async {
    for (final entries in <List<IceServerEntry>>[
      [],
      [IceServerEntry(urls: ['stun:stun.invalid'])],
      [IceServerEntry(urls: ['turn:relay.invalid'])],
      [
        IceServerEntry(
          urls: ['turns:relay.invalid?transport=udp'],
          username: 'user',
          credential: 'fixture',
        ),
      ],
    ]) {
      final session = ClientSession(
        signalingUrl: server,
        iceServers: entries,
        relayOnly: true,
      );
      addTearDown(session.dispose);
      await expectLater(
        session.connect('123456789', '123456', 'fixture'),
        throwsA(isA<SignalingApiException>()
            .having((e) => e.code, 'code', 'TURN_UNAVAILABLE')),
      );
      expect(session.state, SessionState.failed);
      expect(session.failureReason, 'TURN_UNAVAILABLE');
      expect(session.peerConnection, isNull);
    }
  });

  test('原生 WebRTC 收到 relay 策略与全部可用中继，失败后不重试直连', () async {
    const channel = MethodChannel('FlutterWebRTC.Method');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final configurations = <Map>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'createPeerConnection') {
        configurations.add(call.arguments['configuration'] as Map);
        throw PlatformException(code: 'fixture-error');
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    const turn = ['turn:one.invalid', 'turns:two.invalid:443?transport=tcp'];
    final mixed = IceServerEntry.parse({
      ...auth,
      'urls': ['stun:stun.invalid', ...turn],
    })!;
    await expectLater(
      createRemotingPeerConnection(requireTurnServers([mixed]), relayOnly: true),
      throwsA(isA<SignalingApiException>()
          .having((e) => e.code, 'code', 'TURN_FAILED')),
    );
    expect(configurations, [
      {
        'iceTransportPolicy': 'relay',
        'iceServers': [
          {...auth, 'urls': turn},
        ],
        'bundlePolicy': 'max-bundle',
        'sdpSemantics': 'unified-plan',
      },
    ]);

    // 被控端与默认模式仍可使用完整 ICE 列表。
    await expectLater(createRemotingPeerConnection([mixed]), throwsStateError);
    expect(configurations, hasLength(2));
    expect(configurations.last['iceTransportPolicy'], isNull);
    expect(configurations.last['iceServers'], [mixed.toRtcConfig()]);
  });

  test('中继候选按类型字段判定，不能由其他属性冒充', () {
    const relay = 'candidate:1 1 UDP 1 192.0.2.2 4200 typ relay';
    expect(isRelayCandidate(relay), isTrue);
    expect(isRelayDescription('v=0\r\n'), isTrue);
    expect(isRelayDescription('v=0\r\na=$relay\r\n'), isTrue);
    for (final type in ['host', 'srflx', 'prflx']) {
      final direct = 'candidate:1 1 UDP 1 192.0.2.2 4200 typ $type';
      expect(isRelayCandidate('$direct typ relay'), isFalse);
      expect(isRelayDescription('a=$relay\r\na=$direct\r\n'), isFalse);
    }
    expect(isRelayCandidate(null), isFalse);
  });

  test('WebRTC 初始化失败不回显 ICE 配置和平台异常内容', () async {
    const channel = MethodChannel('FlutterWebRTC.Method');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'createPeerConnection') {
        throw PlatformException(
            code: 'fixture-error', message: 'turn:fixture.invalid');
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await expectLater(
      createRemotingPeerConnection([]),
      throwsA(isA<StateError>().having((e) => e.message, 'message',
          'RTCPeerConnection creation failed (PlatformException)')),
    );
  });
}
