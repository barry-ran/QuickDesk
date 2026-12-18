import 'dart:convert';

import '../account/account_service.dart';
import '../host/host_credential_store.dart';
import '../core/access_security.dart';
import '../protocol/session_access.dart';
import 'signaling_api.dart';
import 'signaling_http.dart';

typedef Payload = Map<String, dynamic>;

Never _invalid() =>
    throw const FormatException('Invalid device access response');

String _field(Payload row, String key) {
  final value = row[key];
  if (value is! String || value.isEmpty) _invalid();
  return value;
}

String _id(String value) {
  if (!RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(value)) _invalid();
  return value;
}

DateTime _deadline(Payload row) {
  final value = DateTime.tryParse(_field(row, 'expires_at'));
  if (value == null || !value.isAfter(DateTime.now())) {
    throw SignalingApiException(410, 'REQUEST_EXPIRED', 'Access expired');
  }
  return value;
}

class AccessCapabilities {
  final bool legacy, legacyAccount, online, supported, code, password, requests;
  const AccessCapabilities.legacy()
      : legacy = true,
        legacyAccount = true,
        online = true,
        supported = false,
        code = true,
        password = false,
        requests = false;

  AccessCapabilities.from(Payload json)
      : legacy = json['legacy_host'] == true &&
            json['host_supported'] == false &&
            json['online'] == true &&
            json['access_code_enabled'] == true,
        legacyAccount = json['legacy_account'] == true && json['online'] == true &&
            json['access_code_enabled'] == true,
        supported = json['host_supported'] == true && json['online'] == true,
        online = json['online'] == true,
        code = json['access_code_enabled'] == true,
        password = json['password_set'] == true,
        requests = json['allow_requests'] == true {
    if (json['version'] != 2 ||
        json['online'] is! bool ||
        json['host_supported'] is! bool ||
        json['access_code_enabled'] is! bool) {
      _invalid();
    }
  }
}

class DeviceTrust {
  final String id, secret;
  final SessionRole role;
  final DateTime expires;
  DeviceTrust.from(Payload data)
      : id = _id(_field(data, 'id')),
        secret = _field(data, 'secret'),
        role = SessionRole.values.byName(_field(data, 'role')),
        expires = _deadline(data) {
    if (role == SessionRole.preview ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(id) ||
        !RegExp(r'^QDT1-[a-f0-9]{64}$').hasMatch(secret)) {
      _invalid();
    }
  }
  bool get valid => expires.isAfter(DateTime.now());
  bool permits(SessionRole target) =>
      valid &&
      target != SessionRole.preview &&
      (role == target || role == SessionRole.control);
  String encode() => jsonEncode({
        'id': id,
        'secret': secret,
        'role': role.name,
        'expires_at': expires.toUtc().toIso8601String()
      });
}

class AccessTicket {
  final String code, token;
  final SessionRole role;
  final DeviceTrust? trust;
  AccessTicket.from(Payload data, this.role)
      : code = _field(data, 'session_code'),
        token = _field(data, 'signal_token'),
        trust = data['trust'] == null
            ? null
            : DeviceTrust.from(data['trust'] as Payload) {
    _deadline(data);
    if (invitationGrant(code, data['invite_role']) != role ||
        trust != null && !trust!.permits(role)) {
      _invalid();
    }
  }
}

class PendingRequest {
  final String id, _token;
  final DateTime expires;
  final SessionRole role;
  final int days;
  PendingRequest.from(Payload data, this.role, this.days)
      : id = _id(_field(data, 'id')),
        _token = _field(data, 'poll_token'),
        expires = _deadline(data);
}

class AccessPolicy {
  final bool code, password, requests;
  AccessPolicy.from(Payload data)
      : code = data['access_code_enabled'] == true,
        password = data['password_set'] == true,
        requests = data['allow_requests'] == true {
    if (data['access_code_enabled'] is! bool ||
        data['password_set'] is! bool ||
        data['allow_requests'] is! bool) {
      _invalid();
    }
  }
}

bool validPassword(String password) {
  if (sessionCredential(password)) return false;
  final length = utf8.encode(password).length;
  return length >= 10 &&
      length <= 72 &&
      RegExp(r'\p{L}', unicode: true).hasMatch(password) &&
      RegExp(r'\p{Nd}', unicode: true).hasMatch(password) &&
      !RegExp(r'\p{Cc}', unicode: true).hasMatch(password);
}

class DeviceAccess extends SignalingHttpBase {
  final String device;
  final AccountTokenStore storage;
  final AccountService? _account;
  final int? _epoch;
  final String? _subject;

  DeviceAccess(super.signalingWsUrl, String id,
      {super.apiKey,
      AccountService? account,
      this.storage = const SecureAccountTokenStore()})
      : device = _id(id),
        _account = account,
        _epoch = account?.sessionEpoch,
        _subject = _identity(account);

  static String? _identity(AccountService? account) {
    if (account == null || !account.isLoggedIn) return 'guest';
    final id = account.user['id']?.toString() ?? '';
    return RegExp(r'^[1-9]\d*$').hasMatch(id) ? 'account_$id' : null;
  }

  bool get _current =>
      _subject != null &&
      _account?.sessionEpoch == _epoch &&
      _identity(_account) == _subject &&
      (_account == null ||
          (_account.signalingUrl == signalingWsUrl && _account.apiKey == apiKey));

  String get _base => '/v1/devices/$device/access';
  String get _origin => HostCredentialStore.scopeFor(signalingWsUrl, apiKey);
  String get _key => 'trust_v2_${_origin}_${_subject}_$device';
  String get _legacyKey => 'trust_${_origin}_$device';

  bool get secure => secureSignaling(signalingWsUrl);

  void _requireSecure() {
    if (!secure) {
      throw SignalingApiException(
          0, 'TLS_REQUIRED', 'Secure signaling required');
    }
  }

  Future<AccessCapabilities> capabilities() async {
    try {
      return AccessCapabilities.from(
          await requestJson('GET', '$_base/capabilities'));
    } on SignalingApiException catch (e) {
      if ([404, 405, 501].contains(e.statusCode) &&
          e.code != 'DEVICE_NOT_FOUND') {
        return const AccessCapabilities.legacy();
      }
      rethrow;
    }
  }

  Future<DeviceTrust?> savedTrust() => _readTrust(_key);

  // Older records have no account identity. Only an explicit local decision
  // may bind one to the current account or guest profile.
  Future<DeviceTrust?> legacyTrust() => _readTrust(_legacyKey);

  Future<DeviceTrust?> _readTrust(String key) async {
    if (!secure || !_current) return null;
    final value = await storage.read(key);
    if (value == null || !_current) return null;
    try {
      final data = jsonDecode(value);
      return data is Payload ? DeviceTrust.from(data) : null;
    } on SignalingApiException catch (e) {
      if (e.code != 'REQUEST_EXPIRED') rethrow;
      return null;
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
  }

  Future<void> bindLegacyTrust(DeviceTrust selected) async {
    final legacy = await legacyTrust();
    if (legacy == null ||
        legacy.id != selected.id ||
        legacy.secret != selected.secret ||
        await savedTrust() != null) {
      _invalid();
    }
    await _rotate(legacy);
    await storage.delete(_legacyKey);
  }

  Future<void> forget() => storage.delete(_key);

  Future<void> _rotate(DeviceTrust trust) async {
    if (!_current || !trust.valid) _invalid();
    final encoded = trust.encode();
    await storage.write(_key, encoded);
    if (await storage.read(_key) != encoded) {
      throw const AccountException(0, 'SECURE_STORAGE', 'Could not save trust');
    }
  }

  Future<AccessTicket> signIn(AccessCapabilities caps, SessionRole role,
      {String? password, DeviceTrust? trust}) async {
    _requireSecure();
    if (!caps.supported ||
        (trust == null) == (password == null) ||
        (trust != null && !trust.permits(role)) ||
        (password != null && (!caps.password || !validPassword(password)))) {
      _invalid();
    }
    if (trust != null) {
      final current = await savedTrust();
      if (current == null ||
          current.id != trust.id ||
          current.secret != trust.secret ||
          !current.permits(role)) {
        throw SignalingApiException(403, 'TRUST_INVALID', 'Trust unavailable');
      }
    }
    final Payload data;
    try {
      data = await requestJson('POST', '$_base/connect', body: {
        'method': trust == null ? 'password' : 'trusted',
        'role': role.name,
        if (password != null) 'password': password,
        if (trust != null) ...{
          'trust_id': trust.id,
          'trust_secret': trust.secret
        },
      });
    } on SignalingApiException catch (e) {
      if (trust != null && e.code == 'TRUST_INVALID') {
        final current = await savedTrust();
        if (current?.id == trust.id && current?.secret == trust.secret) {
          await forget();
        }
      }
      rethrow;
    }
    final ticket = AccessTicket.from(data, role);
    if (trust != null) {
      final next = ticket.trust;
      if (next == null ||
          next.id != trust.id ||
          next.role != trust.role ||
          next.secret == trust.secret) {
        _invalid();
      }
      await _rotate(next);
    } else if (ticket.trust != null) {
      _invalid();
    }
    return ticket;
  }

  Future<AccessTicket> owner(AccountService account, SessionRole role) async {
    _requireSecure();
    if (account.signalingUrl != signalingWsUrl || account.apiKey != apiKey) {
      _invalid();
    }
    final data = await account.request(
        'POST', '/v1/me/devices/$device/access/connect',
        body: {'role': role.name});
    return AccessTicket.from(data, role);
  }

  Future<PendingRequest> requestApproval(
      AccessCapabilities caps, SessionRole role, int days) async {
    _requireSecure();
    if (!caps.supported ||
        !caps.requests ||
        !const [0, 1, 7, 30].contains(days)) {
      _invalid();
    }
    final trust = days > 0 ? await savedTrust() : null;
    if (!_current) _invalid();
    final result = await requestJson('POST', '$_base/requests', body: {
      'role': role.name,
      'name': 'Android',
      'trust_days': days,
      if (trust != null) ...{
        'trust_id': trust.id,
        'trust_secret': trust.secret,
      },
    });
    return PendingRequest.from(result, role, days);
  }

  Future<AccessTicket?> poll(PendingRequest pending,
      {bool Function()? active}) async {
    _requireSecure();
    final data = await requestJson('POST', '$_base/requests/${pending.id}/poll',
        body: {'poll_token': pending._token});
    if (active != null && !active()) return null;
    if (data['status'] == 'pending') return null;
    if (data['status'] == 'denied') {
      throw SignalingApiException(403, 'REQUEST_DENIED', 'Request declined');
    }
    if (data['status'] != 'approved') _invalid();
    final ticket = AccessTicket.from(data, pending.role);
    if (ticket.trust != null) {
      if (pending.days == 0 || ticket.trust!.role != pending.role) _invalid();
      await _rotate(ticket.trust!);
    }
    return ticket;
  }

  Future<void> cancel(PendingRequest pending) async {
    _requireSecure();
    await requestJson('POST', '$_base/requests/${pending.id}/cancel',
        body: {'poll_token': pending._token});
  }

  Future<AccessPolicy> policy(String secret,
      {String? password, bool? code, bool? requests}) async {
    _requireSecure();
    if (password != null && password.isNotEmpty && !validPassword(password)) {
      _invalid();
    }
    final body = {
      if (password != null) 'password': password,
      if (code != null) 'access_code_enabled': code,
      if (requests != null) 'allow_requests': requests
    };
    return AccessPolicy.from(await requestJson(
        body.isEmpty ? 'GET' : 'PUT', '$_base/settings',
        bearer: secret, body: body.isEmpty ? null : body));
  }

  Future<List<Payload>> incoming(String secret) async {
    _requireSecure();
    final data = await requestJson('GET', '$_base/requests', bearer: secret);
    return (data['items'] as List)
        .cast<Payload>()
        .where((r) =>
            r['id'] is String &&
            r['name'] is String &&
            const ['view', 'control', 'file'].contains(r['role']) &&
            const [0, 1, 7, 30].contains(r['trust_days']) &&
            DateTime.tryParse('${r['expires_at']}')?.isAfter(DateTime.now()) ==
                true)
        .toList();
  }

  Future<void> decide(String secret, Payload row,
      {required bool allow, int days = 0}) async {
    _requireSecure();
    if ((allow && row['role'] == 'file') ||
        !const [0, 1, 7, 30].contains(days) ||
        days > (row['trust_days'] as int) ||
        (!allow && days != 0)) {
      _invalid();
    }
    await requestJson(
        'POST', '$_base/requests/${_id(_field(row, "id"))}/decision',
        bearer: secret, body: {'allow': allow, 'trust_days': days});
  }

  Future<List<Payload>> trusted(
      {String? secret, AccountService? account, String? revoke}) async {
    _requireSecure();
    if ((secret == null) == (account == null) ||
        account != null &&
            (account.signalingUrl != signalingWsUrl ||
                account.apiKey != apiKey)) {
      _invalid();
    }
    final path = account == null
        ? '$_base/trusted'
        : '/v1/me/devices/$device/access/trusted';
    Future<Payload> call(String method, String path) =>
        account?.request(method, path) ??
        requestJson(method, path, bearer: secret);
    if (revoke != null) await call('DELETE', '$path/${_id(revoke)}');
    final data = await call('GET', path);
    return (data['items'] as List).cast<Payload>();
  }
}
