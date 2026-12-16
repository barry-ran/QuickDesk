import 'dart:typed_data';

import 'session_access.dart';

/// Verified signaling envelope for one incoming session-initiate only.
/// The verifier is never placed in Jingle, an event stream or a log.
class ServerGrant {
  final SessionRole ceiling;
  final String _client;
  Uint8List? _verifier;

  ServerGrant._(this.ceiling, this._client, this._verifier);

  static ServerGrant? parse(String context, String client, Object? value) {
    if (context.isEmpty || value is! Map || value['context'] != context ||
        !RegExp(r'^qdi_[a-zA-Z0-9_-]{1,124}$').hasMatch(client)) {
      return null;
    }
    final verifier = value['verifier'];
    if (verifier is! String || !RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(verifier)) {
      return null;
    }
    // A mobile host has no file service. Reject file grants before media.
    final role = switch (value['role']) {
      'view' => SessionRole.view,
      'control' => SessionRole.control,
      _ => null,
    };
    if (role == null) return null;
    final bytes = Uint8List(32);
    for (var i = 0; i < bytes.length; ++i) {
      bytes[i] = int.parse(verifier.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return ServerGrant._(role, client, bytes);
  }

  Uint8List? consume(String device, String sender) {
    final bytes = _verifier;
    _verifier = null;
    return sender == '$device@quickdesk.local/chromoting_ftl_$_client' ? bytes : null;
  }
}
