import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quickdesk_android/api/host_api.dart';
import 'package:quickdesk_android/api/signaling_api.dart';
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
