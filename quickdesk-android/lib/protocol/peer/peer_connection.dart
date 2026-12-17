/// peer_connection.dart - RTCPeerConnection 工厂
library;

import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../api/signaling_api.dart' show IceServerEntry, SignalingApiException;

/// 强制中继时只保留通过相同地址和凭据校验的 TURN 条目。
List<IceServerEntry> requireTurnServers(List<IceServerEntry> servers) {
  final turns = servers
      .map((entry) => IceServerEntry.parse(entry.toRtcConfig(), turnOnly: true))
      .whereType<IceServerEntry>()
      .toList();
  if (turns.isEmpty) {
    throw SignalingApiException(0, 'TURN_UNAVAILABLE', '');
  }
  return turns;
}

/// 创建与 Chromium Remoting 对齐的 PeerConnection：
/// max-bundle（所有通道复用单一传输）+ unified-plan。
Future<RTCPeerConnection> createRemotingPeerConnection(
  List<IceServerEntry> iceServers, {
  bool relayOnly = false,
}) async {
  try {
    return await createPeerConnection({
      'iceServers': iceServers.map((e) => e.toRtcConfig()).toList(),
      if (relayOnly) 'iceTransportPolicy': 'relay',
      'bundlePolicy': 'max-bundle',
      'sdpSemantics': 'unified-plan',
    });
  } catch (e) {
    // 平台异常可能包含完整 ICE 地址或凭据，向上层只报告异常类型。
    if (relayOnly) {
      throw SignalingApiException(0, 'TURN_FAILED', '');
    }
    throw StateError('RTCPeerConnection creation failed (${e.runtimeType})');
  }
}
