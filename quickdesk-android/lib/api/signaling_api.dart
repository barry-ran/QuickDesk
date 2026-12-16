/// signaling_api.dart - 信令服务器 REST 客户端（主控端所需的最小集合）
///
/// 对照 SignalingServer/docs/user-api-docs.md 与 WebClient 的调用方式：
///   POST /v1/devices/:device_id/access-code:verify → signal_token
///   GET  /v1/ice-config                            → STUN/TURN 列表
library;

import 'signaling_http.dart';
import '../protocol/session_access.dart';

export 'signaling_http.dart' show IceServerEntry, SignalingApiException;

SessionRole? invitationGrant(String code, Object? role) {
  if (!code.startsWith('QDI1-')) return null;
  if (!RegExp(r'^QDI1-[a-f0-9]{26}$').hasMatch(code)) {
    throw SignalingApiException(400, 'INVALID_CODE', 'Invalid invitation');
  }
  return switch (role) {
    'view' => SessionRole.view,
    'file' => SessionRole.file,
    'control' => SessionRole.control,
    _ => throw SignalingApiException(403, 'INVALID_CODE', 'Missing invitation role'),
  };
}

class SignalingApi extends SignalingHttpBase {
  SessionRole? inviteRole;
  SessionRole authorizedRole(SessionRole requested) =>
      inviteRole == null || inviteRole == SessionRole.control ? requested : inviteRole!;
  SignalingApi(super.signalingWsUrl, {super.apiKey});

  /// 校验访问码并换取一次性 signal_token
  Future<String> verifyAccessCode(String deviceId, String accessCode) async {
    inviteRole = null;
    if (accessCode.startsWith('QDL1-') || accessCode.startsWith('QDT1-')) {
      throw SignalingApiException(400, 'INVALID_CODE', 'Not an access code');
    }
    final json = await requestJson(
      'POST',
      '/v1/devices/${Uri.encodeComponent(deviceId)}/access-code:verify',
      body: {'code': accessCode},
    );
    final token = json['signal_token'] as String?;
    if (token == null || token.isEmpty) {
      throw SignalingApiException(200, 'NO_TOKEN', 'missing signal_token');
    }
    inviteRole = invitationGrant(accessCode, json['invite_role']);
    return token;
  }

  /// 获取 ICE 配置（STUN/TURN），失败返回空列表
  Future<List<IceServerEntry>> getIceServers() => fetchIceServers();
}
