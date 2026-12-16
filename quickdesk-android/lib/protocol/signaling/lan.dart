/// Local-only signaling. Neither endpoint discovery nor cloud auth is involved.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../../core/rand_id.dart';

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

bool localDescription(String value) =>
    const LineSplitter().convert(value).every((line) =>
        !line.toLowerCase().startsWith('a=candidate:') ||
        localCandidate(line.substring(2)));

String lanProof(String device, String nonce, String code) =>
    Hmac(sha256, utf8.encode(code))
        .convert(utf8.encode('QD-LAN/1\n$device\n$nonce'))
        .toString();

bool _matches(String expected, Object? value) {
  if (value is! String || value.length != expected.length) return false;
  var difference = 0;
  for (var i = 0; i < expected.length; i++) {
    difference |= value.codeUnitAt(i) ^ expected.codeUnitAt(i);
  }
  return difference == 0;
}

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

  // Pin this HTTP upgrade to the exact numeric address and reject redirects.
  // A default client could honor a proxy or follow a redirect to another host.
  Future<WebSocket> _open(String path) async {
    final client = HttpClient()
      ..connectionTimeout = _timeout
      ..findProxy = (_) => 'DIRECT';
    try {
      final req = await client.get(ip, port, path).timeout(_timeout);
      req.followRedirects = false;
      final key = base64Encode(
          List<int>.generate(16, (_) => Random.secure().nextInt(256)));
      req.headers.set('Connection', 'Upgrade');
      req.headers.set('Upgrade', 'websocket');
      req.headers.set('Sec-WebSocket-Version', '13');
      req.headers.set('Sec-WebSocket-Key', key);
      final result = await req.close().timeout(_timeout);
      final expected = base64Encode(sha1
          .convert(ascii.encode('$key' '258EAFA5-E914-47DA-95CA-C5AB0DC85B11'))
          .bytes);
      if (result.statusCode != 101 ||
          result.headers.value('Upgrade')?.toLowerCase() != 'websocket' ||
          result.headers.value('Sec-WebSocket-Accept') != expected) {
        _reject();
      }
      final socket = await result.detachSocket();
      return WebSocket.fromUpgradedSocket(socket,
          serverSide: false, compression: CompressionOptions.compressionOff);
    } finally {
      client.close(force: true);
    }
  }

  Future<WebSocket> signal() => _open(_signal);
  Future<LanGrant> authorize(String code) async {
    if (!isLanCode(code)) _reject();
    final socket = await _open(_preflight);
    final frames = StreamIterator(socket);
    try {
      final hello = await _receive(frames);
      final device = hello['device_id'];
      final nonce = hello['nonce'];
      if (hello['type'] != 'lan_challenge' ||
          device is! String ||
          !_id.hasMatch(device) ||
          nonce is! String ||
          !_hex.hasMatch(nonce)) {
        _reject();
      }
      socket.add(jsonEncode(
          {'type': 'lan_proof', 'proof': lanProof(device, nonce, code)}));
      final ready = await _receive(frames);
      final token = ready['signal_token'];
      final id = ready['client_id'];
      if (ready['type'] != 'lan_ready' ||
          ready['device_id'] != device ||
          token is! String ||
          !RegExp(r'^QDL1-[a-f0-9]{32}-[a-f0-9]{32}$').hasMatch(token) ||
          id is! String ||
          id != 'qdl_client_${token.substring(5, 37)}') {
        _reject();
      }
      return LanGrant._(this, device, id, token);
    } finally {
      unawaited(socket.close());
      unawaited(frames.cancel());
    }
  }
}

class LanGrant {
  final LanEndpoint endpoint;
  final String device, client, token;
  const LanGrant._(this.endpoint, this.device, this.client, this.token);
}

class LanListener {
  final LanEndpoint endpoint;
  final String device, code;
  final void Function(String message, String client) onMessage;
  final void Function(String client) onClose;
  final void Function() onFailure;

  LanListener(
      {required this.endpoint,
      required this.device,
      required this.code,
      required this.onMessage,
      required this.onClose,
      required this.onFailure});

  HttpServer? _server;
  final _pending = <String, ({String ip, DateTime expiry})>{};
  final _sockets = <WebSocket>{};
  final _peers = <String, WebSocket>{};
  final _cooldown = <String, DateTime>{};
  bool _closed = false;
  int _active = 0;

  Future<void> start() async {
    if (!_id.hasMatch(device) || !isLanCode(code) || _server != null || _closed) {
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
      _pending.removeWhere((_, v) => v.expiry.isBefore(now));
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
      socket.pingInterval = const Duration(seconds: 30);
      stream = StreamIterator(socket);
      if (path == _preflight) {
        final nonce = randomHex(32);
        socket.add(jsonEncode(
            {'type': 'lan_challenge', 'device_id': device, 'nonce': nonce}));
        final proof = await _receive(stream);
        if (_closed ||
            proof['type'] != 'lan_proof' ||
            !_matches(lanProof(device, nonce, code), proof['proof'])) {
          if (_cooldown.length < 256) {
            _cooldown[ip] = DateTime.now().add(const Duration(seconds: 3));
          }
          _reject();
        }
        if (_pending.length >= 24) _reject();
        final id = randomHex(32);
        final token = 'QDL1-$id-${randomHex(32)}';
        _pending[token] =
            (ip: ip, expiry: DateTime.now().add(const Duration(seconds: 20)));
        socket.add(jsonEncode({
          'type': 'lan_ready',
          'device_id': device,
          'client_id': 'qdl_client_$id',
          'signal_token': token
        }));
        return;
      }
      final auth = await _receive(stream);
      final token = auth['signal_token'];
      final ticket = _pending[token];
      final client = auth['client_id'];
      if (_closed ||
          ticket == null ||
          ticket.ip != ip ||
          ticket.expiry.isBefore(DateTime.now()) ||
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
      bound = client;
      socket.add(jsonEncode({'type': 'auth_ok'}));
      while (!_closed && await stream.moveNext()) {
        if (_closed) break;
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
        if (!_closed) onClose(bound);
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
