/// peer_connection.dart - RTCPeerConnection 工厂
library;

import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../api/signaling_api.dart' show IceServerEntry;

/// 创建与 Chromium Remoting 对齐的 PeerConnection：
/// max-bundle（所有通道复用单一传输）+ unified-plan。
Future<RTCPeerConnection> createRemotingPeerConnection(
    List<IceServerEntry> iceServers) async {
  try {
    return await createPeerConnection({
      'iceServers': iceServers.map((e) => e.toRtcConfig()).toList(),
      'bundlePolicy': 'max-bundle',
      'sdpSemantics': 'unified-plan',
    });
  } catch (e) {
    // 平台异常可能包含完整 ICE 地址或凭据，向上层只报告异常类型。
    throw StateError('RTCPeerConnection creation failed (${e.runtimeType})');
  }
}
