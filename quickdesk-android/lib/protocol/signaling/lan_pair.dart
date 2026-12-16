import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import '../../account/account_service.dart';
import '../../core/rand_id.dart';
import '../session_access.dart';

typedef PairFrame = Map<String, dynamic>;
typedef ReviewLocal = Future<bool> Function(LanReview);

class LanReview {
  final String peer, sas;
  final SessionRole role;
  final int days;
  final DateTime deadline;
  final _done = Completer<void>();
  LanReview(this.peer, this.sas, this.role, this.days, this.deadline);
  void end() {
    if (!_done.isCompleted) _done.complete();
  }

  Future<void> get ended => _done.future;
}

Never _bad() => throw const FormatException('Invalid LAN authorization');
String _hex(List<int> raw) =>
    raw.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
Uint8List _bytes(String text) => Uint8List.fromList([
      for (var i = 0; i < text.length; i += 2)
        int.parse(text.substring(i, i + 2), radix: 16)
    ]);
String _join(List<Object> fields) => fields.join('\n');
String nonceHex(Object? value) {
  if (value is! String || !RegExp(r'^[0-9a-f]{32}$').hasMatch(value)) _bad();
  return value;
}

String _point(Object? value) {
  if (value is! String || !RegExp(r'^04[0-9a-f]{128}$').hasMatch(value)) _bad();
  return value;
}

bool proofMatches(String expected, Object? actual) {
  if (actual is! String || expected.length != actual.length) return false;
  var bits = 0;
  for (var i = 0; i < expected.length; i++) {
    bits |= expected.codeUnitAt(i) ^ actual.codeUnitAt(i);
  }
  return bits == 0;
}

/// Ephemeral private keys are generated and consumed by the Android provider.
class LanExchange {
  static const _channel = MethodChannel('quickdesk/lan_keys');
  final String _handle = randomHex(32);
  Future<String> open() async => _point(_hex(
      (await _channel.invokeMethod<Uint8List>('open', {'handle': _handle}))!));
  Future<Uint8List> agree(String peer) async =>
      (await _channel.invokeMethod<Uint8List>(
          'agree', {'handle': _handle, 'peer': _bytes(_point(peer))}))!;
  Future<void> close() async =>
      _channel.invokeMethod<void>('close', {'handle': _handle});
}

class PairCommit {
  final String device, nonce, clientKey, clientNonce;
  final SessionRole role;
  final int days;
  PairCommit(this.device, this.nonce, this.clientKey, this.clientNonce,
      this.role, this.days) {
    if (!RegExp(r'^\d{9}$').hasMatch(device) ||
        !const [0, 1, 7, 30].contains(days) ||
        role == SessionRole.preview) {
      _bad();
    }
    _point(clientKey);
    nonceHex(nonce);
    nonceHex(clientNonce);
  }
  String get transcript => _join([
        'QD-LAN-PAIR/1',
        device,
        nonce,
        clientKey,
        clientNonce,
        role.name,
        days
      ]);
  String get digest => sha256.convert(utf8.encode(transcript)).toString();
  PairFrame get request => {
        'type': 'lan_pair',
        'public_key': clientKey,
        'role': role.name,
        'days': days,
        'commit': digest
      };
  LanKeys finish(String hostKey, String hostNonce, List<int> shared) {
    if (shared.length != 32 ||
        shared.every((v) => v == 0) ||
        hostKey == clientKey) {
      _bad();
    }
    final body = _join([transcript, _point(hostKey), nonceHex(hostNonce)]);
    final key = Hmac(sha256, sha256.convert(utf8.encode(body)).bytes)
        .convert(shared)
        .bytes;
    return LanKeys((label) => Hmac(sha256, key)
        .convert([...utf8.encode('$label\n$body'), 1]).toString());
  }
}

class LanKeys {
  final String Function(String label) derive;
  const LanKeys(this.derive);
  String get sas => derive('sas').substring(0, 10).toUpperCase();
  String get session => 'QDL1-${derive('session').substring(0, 32)}';
  String get id => derive('id').substring(0, 32);
  String get secret => derive('trust');
  String approved(int expires, String token) =>
      derive('approved/$expires/$token');
}

class LocalTrust {
  final String id, secret, device, endpoint, peer;
  final int days, expires, created;
  final SessionRole role;
  int used;
  LocalTrust(
      {required this.id,
      required this.secret,
      required this.device,
      required this.endpoint,
      required this.peer,
      required this.days,
      required this.expires,
      required this.role,
      required this.created,
      this.used = 0}) {
    nonceHex(id);
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(secret) ||
        !RegExp(r'^\d{9}$').hasMatch(device) ||
        !const [1, 7, 30].contains(days) ||
        role == SessionRole.preview) {
      _bad();
    }
  }
  static int get now => DateTime.now().millisecondsSinceEpoch ~/ 1000;
  bool get valid => expires > now;
  factory LocalTrust.from(PairFrame row) => LocalTrust(
      id: row['id'],
      secret: row['secret'],
      device: row['device'],
      endpoint: row['endpoint'],
      peer: row['peer'],
      role: SessionRole.values.byName(row['role']),
      days: row['days'],
      created: row['created'],
      expires: row['expires'],
      used: row['used']);
  PairFrame toJson() => {
        'id': id,
        'secret': secret,
        'device': device,
        'endpoint': endpoint,
        'peer': peer,
        'role': role.name,
        'days': days,
        'expires': expires,
        'created': created,
        'used': used
      };
  LanKeys resume(String nonce, String clientNonce) {
    if (!valid) _bad();
    final body = _join([
      'QD-LAN-TRUST/1',
      device,
      nonceHex(nonce),
      id,
      nonceHex(clientNonce),
      role.name
    ]);
    return LanKeys((label) => Hmac(sha256, _bytes(secret))
        .convert(utf8.encode('$label\n$body'))
        .toString());
  }
}

class LocalTrustStore {
  final AccountTokenStore storage;
  final bool host;
  const LocalTrustStore(
      {required this.host, this.storage = const SecureAccountTokenStore()});
  String get _key =>
      host ? 'lan_authorized_hosts_v1' : 'lan_authorized_clients_v1';
  static Future<void> _writes = Future<void>.value();

  Future<List<LocalTrust>> _read() async {
    final raw = await storage.read(_key);
    if (raw == null) return [];
    final rows = jsonDecode(raw) as List;
    return rows
        .cast<PairFrame>()
        .map(LocalTrust.from)
        .where((v) => v.valid)
        .toList();
  }

  Future<List<LocalTrust>> all() async {
    await _writes;
    return _read();
  }

  Future<LocalTrust?> find(String id) async =>
      (await all()).where((v) => v.id == id).firstOrNull;

  Future<void> _update(void Function(List<LocalTrust>) change) {
    final task = _writes.then((_) async {
      final rows = await _read();
      change(rows);
      if (rows.length > 64) _bad();
      final next = jsonEncode(rows);
      await storage.write(_key, next);
      if (await storage.read(_key) != next) {
        throw const AccountException(
            0, 'SECURE_STORAGE', 'Unable to save LAN trust');
      }
    });
    _writes = task.catchError((Object _) {});
    return task;
  }

  Future<void> remove(String id) =>
      _update((rows) => rows.removeWhere((v) => v.id == id));
  Future<void> store(LocalTrust record) => _update((rows) {
        if (!record.valid) _bad();
        rows.removeWhere((v) =>
            v.id == record.id ||
            !host &&
                v.endpoint == record.endpoint &&
                v.device == record.device &&
                v.role == record.role);
        rows.add(record);
      });

  // Never recreate an entry revoked while a handshake was in flight.
  Future<void> touch(LocalTrust record) => _update((rows) {
        final original = rows.where((v) => v.id == record.id).firstOrNull;
        if (original == null ||
            original.secret != record.secret ||
            !original.valid) {
          _bad();
        }
        original.used = LocalTrust.now;
      });
}
