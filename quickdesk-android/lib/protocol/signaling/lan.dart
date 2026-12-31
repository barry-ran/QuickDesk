/// Local-only signaling. Neither endpoint discovery nor cloud auth is involved.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'socket_upgrade.dart';

import 'package:crypto/crypto.dart';

import '../../core/rand_id.dart';
import '../session_access.dart';
import 'lan_pair.dart';

part 'lan_authorization.dart';

const _timeout = Duration(seconds: 6);
const _preflight = '/v1/lan';
const _signal = '/v1/realtime/signal';
const _maxFrame = 256 * 1024;
final _id = RegExp(r'^\d{9}$');
final _hex = RegExp(r'^[a-f0-9]{32}$');

bool isLanCode(String code) =>
    code.startsWith('QDL1-') && _hex.hasMatch(code.substring(5));
String newLanCode() => 'QDL1-${randomHex(32)}';

bool privateIp(String address) {
  if (!RegExp(r'^[0-9.]{7,15}$').hasMatch(address)) return false;
  final parsed = InternetAddress.tryParse(address);
  if (parsed == null ||
      parsed.address != address ||
      parsed.type != InternetAddressType.IPv4) {
    return false;
  }
  final bytes = parsed.rawAddress;
  return address == '127.0.0.1' ||
      bytes[0] == 10 ||
      bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31 ||
      bytes[0] == 192 && bytes[1] == 168;
}

bool localCandidate(String? value) {
  if (value == null || value.contains('\n') || value.contains('\r')) {
    return false;
  }
  final tokens = value.trim().split(RegExp(r'\s+'));
  return tokens.length >= 8 &&
      tokens[0].startsWith('candidate:') &&
      privateIp(tokens[4]) &&
      tokens[6] == 'typ' &&
      tokens[7] == 'host' &&
      !tokens.contains('raddr');
}

bool _localSdpLine(String line) =>
    !line.trim().toLowerCase().startsWith('a=candidate:') ||
    localCandidate(line.trim().substring(2));

bool localDescription(String value) =>
    const LineSplitter().convert(value).every(_localSdpLine);

/// Keep the same private IPv4 host-only policy as trickle ICE, but discard
/// unsupported embedded candidates individually instead of rejecting valid SDP.
/// A description with no candidates is valid until trickle gathering completes.
String filterLanSdp(String value) {
  final lines = const LineSplitter().convert(value);
  final filtered = lines.where(_localSdpLine).toList();
  if (filtered.length == lines.length) return value;
  return filtered.isEmpty ? '' : '${filtered.join('\r\n')}\r\n';
}

String lanProof(String device, String nonce, String code) =>
    Hmac(sha256, utf8.encode(code))
        .convert(utf8.encode('QD-LAN/1\n$device\n$nonce'))
        .toString();

Never _reject() => throw const FormatException('LAN authentication failed');
typedef Frame = Map<String, dynamic>;
Frame _frame(dynamic message) {
  if (message is! String || message.length > _maxFrame) _reject();
  final data = jsonDecode(message);
  if (data is! Frame) _reject();
  return data;
}

Future<Frame> _receive(StreamIterator<dynamic> stream) async {
  if (!await stream.moveNext().timeout(_timeout)) _reject();
  return _frame(stream.current);
}

class LanEndpoint {
  final String ip;
  final int port;
  const LanEndpoint._(this.ip, this.port);
  String get address => '$ip:$port';
  String get url => 'ws://$address';

  static LanEndpoint? parse(String text) {
    final parts = text.trim().split(':');
    if (parts.length > 2 || !privateIp(parts.first)) return null;
    if (parts.length == 2 && !RegExp(r'^[0-9]{1,5}$').hasMatch(parts.last)) {
      return null;
    }
    final port = parts.length == 1 ? 53211 : int.parse(parts.last);
    if (port < 1024 || port > 65535) return null;
    return LanEndpoint._(parts.first, port);
  }

  static Future<List<String>> interfaces() async => [
        for (final network
            in await NetworkInterface.list(type: InternetAddressType.IPv4))
          for (final address in network.addresses)
            if (privateIp(address.address) && !address.isLoopback)
              address.address
      ];

  Future<WebSocket> _open(String path) =>
      openSignalingSocket('$url$path', direct: true, timeout: _timeout);

  Future<WebSocket> signal() => _open(_signal);
}

class LanGrant {
  final LanEndpoint endpoint;
  final String device, client, token, sessionCode;
  final SessionRole? role;
  const LanGrant._(this.endpoint, this.device, this.client, this.token,
      this.sessionCode, this.role);
}

class LanListener {
  final LanEndpoint endpoint;
  final String device;
  String code;
  final ReviewLocal? review;
  final LocalTrustStore vault;
  final LanExchange Function() exchange;
  bool _reviewing = false;
  LanReview? _liveReview;
  DateTime _nextReview = DateTime.fromMillisecondsSinceEpoch(0);
  final _routes = <String, LanRoute>{};
  LanRoute? route(String client) => _routes[client];

  void changeCode(String value) {
    if (!isLanCode(value)) _reject();
    code = value;
    _pending.clear();
  }

  final void Function(String message, String client) onMessage;
  final void Function(String client) onClose;
  final void Function() onFailure;

  LanListener(
      {required this.endpoint,
      required this.device,
      required this.code,
      this.review,
      this.exchange = LanExchange.new,
      this.vault = const LocalTrustStore(host: true),
      required this.onMessage,
      required this.onClose,
      required this.onFailure});

  HttpServer? _server;
  final _pending = <String, LanRoute>{};
  final _sockets = <WebSocket>{};
  final _peers = <String, WebSocket>{};
  final _cooldown = <String, DateTime>{};
  bool _closed = false;
  int _active = 0;

  Future<void> start() async {
    if (!_id.hasMatch(device) ||
        !isLanCode(code) ||
        _server != null ||
        _closed) {
      _reject();
    }
    final server = await HttpServer.bind(
        InternetAddress(endpoint.ip), endpoint.port,
        backlog: 8);
    if (_closed) {
      await server.close(force: true);
      return;
    }
    _server = server;
    server.idleTimeout = _timeout;
    server.listen(_handle, onError: (Object _) {
      if (!_closed) onFailure();
    }, onDone: () {
      if (!_closed) onFailure();
    });
  }

  Future<void> _handle(HttpRequest request) async {
    ++_active;
    WebSocket? socket;
    StreamIterator<dynamic>? stream;
    String? bound;
    try {
      final ip = request.connectionInfo?.remoteAddress.address;
      final path = request.uri.path;
      final now = DateTime.now();
      _pending.removeWhere((_, v) => !v.valid);
      _cooldown.removeWhere((_, v) => v.isBefore(now));
      if (_closed ||
          _active > 10 ||
          ip == null ||
          !privateIp(ip) ||
          request.method != 'GET' ||
          request.headers['origin'] != null ||
          !WebSocketTransformer.isUpgradeRequest(request) ||
          request.uri.hasQuery ||
          (path != _preflight && path != _signal) ||
          _cooldown.containsKey(ip)) {
        request.response.statusCode = 403;
        await request.response.close();
        return;
      }
      socket = await WebSocketTransformer.upgrade(request,
          compression: CompressionOptions.compressionOff);
      if (_closed) return;
      _sockets.add(socket);
      stream = StreamIterator(socket);
      if (path == _preflight) {
        await _preauthorize(socket, stream, ip);
        return;
      }
      socket.pingInterval = const Duration(seconds: 30);
      final auth = await _receive(stream);
      final token = auth['signal_token'];
      final ticket = _pending[token];
      final client = auth['client_id'];
      if (_closed ||
          ticket == null ||
          ticket.ip != ip ||
          !ticket.valid ||
          auth['type'] != 'auth' ||
          auth['role'] != 'client' ||
          auth['device_id'] != device ||
          client is! String ||
          client != 'qdl_client_${token.substring(5, 37)}' ||
          _peers.containsKey(client)) {
        _reject();
      }
      _pending.remove(token);
      _peers[client] = socket;
      _routes[client] = ticket;
      bound = client;
      socket.add(jsonEncode({'type': 'auth_ok'}));
      while (!_closed && await stream.moveNext()) {
        if (_closed || !identical(_peers[client], socket)) break;
        final frame = _frame(stream.current);
        if (frame['type'] == 'ping') {
          socket.add('{"type":"pong"}');
          continue;
        }
        final xml = frame['payload'];
        if (frame['type'] != null ||
            xml is! String ||
            !xml.startsWith('<') ||
            xml.contains('<!')) {
          _reject();
        }
        onMessage(xml, client);
      }
    } catch (_) {
      // Never log codes, payloads, addresses or proofs.
    } finally {
      --_active;
      if (bound != null) {
        _peers.remove(bound);
        if (_routes.remove(bound) != null && !_closed) onClose(bound);
      }
      if (socket != null) {
        _sockets.remove(socket);
        unawaited(socket.close());
      }
      unawaited(stream?.cancel());
    }
  }

  void send(String client, String xml) {
    if (!_closed) {
      _peers[client]?.add(jsonEncode({'client_id': client, 'payload': xml}));
    }
  }

  void disconnect(String client) {
    unawaited(_peers.remove(client)?.close());
  }

  Future<void> stop() async {
    _closed = true;
    _liveReview?.end();
    _routes.clear();
    _pending.clear();
    _cooldown.clear();
    _peers.clear();
    for (final socket in _sockets.toList()) {
      unawaited(socket.close());
    }
    await _server?.close(force: true);
    _server = null;
  }
}
