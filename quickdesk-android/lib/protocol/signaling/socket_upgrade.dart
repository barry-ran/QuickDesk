import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../../api/signaling_http.dart';

/// Unlike WebSocket.connect, this upgrade never follows HTTP redirects.
/// The next WS frame can contain an account bearer or a single-use ticket.
Future<WebSocket> openSignalingSocket(String url,
    {bool direct = false,
    Duration timeout = const Duration(seconds: 10)}) async {
  final uri = Uri.parse(url);
  if (!const ['ws', 'wss'].contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    throw const FormatException('Invalid signaling address');
  }
  final client = HttpClient()..connectionTimeout = timeout;
  if (direct) client.findProxy = (_) => 'DIRECT';
  try {
    final target = uri.replace(scheme: uri.scheme == 'wss' ? 'https' : 'http');
    final req = await client.getUrl(target).timeout(timeout);
    req.followRedirects = false;
    final random = Random.secure();
    final key =
        base64Encode(List<int>.generate(16, (_) => random.nextInt(256)));
    req.headers.set('Connection', 'Upgrade');
    req.headers.set('Upgrade', 'websocket');
    req.headers.set('Sec-WebSocket-Version', '13');
    req.headers.set('Sec-WebSocket-Key', key);
    final result = await req.close().timeout(timeout);
    final expected = base64Encode(sha1
        .convert(ascii.encode('$key' '258EAFA5-E914-47DA-95CA-C5AB0DC85B11'))
        .bytes);
    if (result.statusCode != 101 ||
        result.headers.value('Upgrade')?.toLowerCase() != 'websocket' ||
        result.headers.value('Sec-WebSocket-Accept') != expected) {
      final status = result.statusCode;
      if (status == 429 || status >= 500) {
        throw SignalingApiException(
          status,
          status == 429 ? 'RATE_LIMITED' : 'SERVICE_UNAVAILABLE',
          'Signaling temporarily unavailable',
          retryAfter: parseRetryAfter(status, result.headers['retry-after']?.firstOrNull),
        );
      }
      throw const FormatException('Signaling upgrade failed');
    }
    final socket = await result.detachSocket();
    return WebSocket.fromUpgradedSocket(socket,
        serverSide: false, compression: CompressionOptions.compressionOff);
  } finally {
    client.close(force: true);
  }
}
