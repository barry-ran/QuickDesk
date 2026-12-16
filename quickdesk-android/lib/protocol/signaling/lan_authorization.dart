part of 'lan.dart';

const _reviewTime = Duration(seconds: 90);

class LanApprovalDisabled implements Exception {
  const LanApprovalDisabled();
}

class LanReviewRejected implements Exception {
  const LanReviewRejected();
}

Future<Frame> _awaitFrame(
    StreamIterator<dynamic> stream, DateTime deadline) async {
  final remaining = deadline.difference(DateTime.now());
  if (remaining <= Duration.zero ||
      !await stream.moveNext().timeout(remaining)) {
    throw const LanReviewRejected();
  }
  return _frame(stream.current);
}

Future<void> _confirmed(ReviewLocal review, LanReview prompt) async {
  final remaining = prompt.deadline.difference(DateTime.now());
  if (remaining <= Duration.zero || !await review(prompt).timeout(remaining)) {
    throw const LanReviewRejected();
  }
}

extension LocalAuthorization on LanEndpoint {
  Future<T> _handshake<T>(
      Future<T> Function(
              WebSocket, StreamIterator<dynamic>, String, String, bool)
          run) async {
    final socket = await _open(_preflight);
    final frames = StreamIterator(socket);
    try {
      final hello = await _receive(frames);
      final device = hello['device_id'];
      if (hello['type'] != 'lan_challenge' ||
          device is! String ||
          !_id.hasMatch(device)) {
        _reject();
      }
      return await run(socket, frames, device, nonceHex(hello['nonce']),
          hello['approval'] == true);
    } finally {
      unawaited(socket.close());
      unawaited(frames.cancel());
    }
  }

  LanGrant _grant(
      Frame ready, String device, String session, SessionRole? role) {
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
    return LanGrant._(this, device, id, token, session, role);
  }

  Future<LanGrant> authorize(String code) async {
    if (!isLanCode(code)) _reject();
    return _handshake((socket, frames, device, nonce, _) async {
      socket.add(jsonEncode(
          {'type': 'lan_proof', 'proof': lanProof(device, nonce, code)}));
      return _grant(await _receive(frames), device, code, null);
    });
  }

  Future<LanGrant> pair(SessionRole role, int days, ReviewLocal review,
          {LocalTrustStore vault = const LocalTrustStore(host: false),
          LanExchange? exchange}) =>
      _handshake((socket, frames, device, nonce, approval) async {
        if (!approval) throw const LanApprovalDisabled();
        final deadline = DateTime.now().add(_reviewTime);
        final key = exchange ?? LanExchange();
        LanReview? prompt;
        try {
          final commit = PairCommit(
              device, nonce, await key.open(), randomHex(32), role, days);
          socket.add(jsonEncode(commit.request));
          final host = await _receive(frames);
          if (host['type'] != 'lan_pair_key') _reject();
          final other = host['public_key'] as String;
          final keys = commit.finish(
              other, nonceHex(host['nonce']), await key.agree(other));
          socket.add(jsonEncode({
            'type': 'lan_reveal',
            'nonce': commit.clientNonce,
            'proof': keys.derive('client')
          }));
          final response = await _receive(frames);
          if (response['type'] != 'lan_review' ||
              !proofMatches(keys.derive('host'), response['proof'])) {
            _reject();
          }
          prompt = LanReview(address, keys.sas, role, days, deadline);
          final next = _awaitFrame(frames, deadline);
          // A disconnect while the code is on screen must dismiss the prompt.
          await Future.any<void>(
              [_confirmed(review, prompt), next.then<void>((_) => _reject())]);
          socket.add(jsonEncode(
              {'type': 'lan_confirm', 'proof': keys.derive('confirm')}));
          final ready = await next;
          final grant = _grant(ready, device, keys.session, role);
          final expires = ready['expires_at'];
          final now = LocalTrust.now;
          if (ready['role'] != role.name ||
              ready['days'] != days ||
              expires is! int ||
              (days == 0
                  ? expires != 0 || ready['trust_id'] != ''
                  : expires <= now ||
                      expires > now + days * 86400 + 120 ||
                      ready['trust_id'] != keys.id) ||
              !proofMatches(
                  keys.approved(expires, grant.token), ready['proof'])) {
            _reject();
          }
          if (days > 0) {
            await vault.store(LocalTrust(
                id: keys.id,
                secret: keys.secret,
                device: device,
                endpoint: address,
                peer: ip,
                days: days,
                expires: expires,
                role: role,
                created: now));
          }
          return grant;
        } finally {
          prompt?.end();
          await key.close();
        }
      });

  Future<LanGrant?> _trust(
          LocalTrust trust, bool forget, LocalTrustStore vault) =>
      _handshake((socket, frames, device, nonce, _) async {
        if (!trust.valid ||
            device != trust.device ||
            address != trust.endpoint ||
            ip != trust.peer) {
          _reject();
        }
        final clientNonce = randomHex(32);
        final keys = trust.resume(nonce, clientNonce);
        socket.add(jsonEncode({
          'type': forget ? 'lan_forget' : 'lan_trust',
          'trust_id': trust.id,
          'nonce': clientNonce,
          'role': trust.role.name,
          'proof': keys.derive(forget ? 'forget' : 'client')
        }));
        final response = await _receive(frames);
        if (forget) {
          if (response['type'] != 'lan_forgotten' ||
              !proofMatches(keys.derive('forgotten'), response['proof'])) {
            _reject();
          }
          return null;
        }
        final grant = _grant(response, device, keys.session, trust.role);
        if (response['role'] != trust.role.name ||
            response['trust_id'] != trust.id ||
            response['days'] != trust.days ||
            response['expires_at'] != trust.expires ||
            !proofMatches(
                keys.approved(trust.expires, grant.token), response['proof'])) {
          _reject();
        }
        await vault.touch(trust);
        return grant;
      });

  Future<LanGrant> trusted(LocalTrust trust,
          {LocalTrustStore vault = const LocalTrustStore(host: false)}) async =>
      (await _trust(trust, false, vault))!;

  Future<bool> forget(LocalTrust trust,
      {LocalTrustStore vault = const LocalTrustStore(host: false)}) async {
    try {
      await _trust(trust, true, vault);
      return true;
    } catch (_) {
      return false;
    } finally {
      await vault.remove(trust.id);
    }
  }
}

class LanRoute {
  final String ip, code, trustId;
  final SessionRole? role;
  final int expires;
  final DateTime deadline = DateTime.now().add(const Duration(seconds: 20));
  bool get valid =>
      deadline.isAfter(DateTime.now()) &&
      (expires == 0 || expires > LocalTrust.now);
  LanRoute(this.ip, this.code,
      {this.role, this.trustId = '', this.expires = 0});
}

extension LocalHostAuthorization on LanListener {
  Future<void> revoke(String id) async {
    await vault.remove(id);
    _pending.removeWhere((_, v) => v.trustId == id);
    for (final entry in _routes.entries.toList()) {
      if (entry.value.trustId == id) {
        _routes.remove(entry.key);
        disconnect(entry.key);
        onClose(entry.key);
      }
    }
  }

  void _issue(WebSocket socket, String ip,
      {SessionRole? role, LanKeys? keys, LocalTrust? trust}) {
    if (_closed || _pending.length >= 24 || trust != null && !trust.valid) {
      _reject();
    }
    final id = randomHex(32);
    final token = 'QDL1-$id-${randomHex(32)}';
    final expires = trust?.expires ?? 0;
    _pending[token] = LanRoute(ip, keys?.session ?? code,
        role: role, trustId: trust?.id ?? '', expires: expires);
    socket.add(jsonEncode({
      'type': 'lan_ready',
      'device_id': device,
      'client_id': 'qdl_client_$id',
      'signal_token': token,
      if (keys != null) ...{
        'role': role!.name,
        'days': trust?.days ?? 0,
        'trust_id': trust?.id ?? '',
        'expires_at': expires,
        'proof': keys.approved(expires, token)
      },
    }));
  }

  Future<void> _preauthorize(
      WebSocket socket, StreamIterator<dynamic> stream, String ip) async {
    final nonce = randomHex(32);
    socket.add(jsonEncode({
      'type': 'lan_challenge',
      'device_id': device,
      'nonce': nonce,
      'approval': review != null
    }));
    final frame = await _receive(stream);
    if (_closed) _reject();
    final type = frame['type'];
    if (type == 'lan_proof' &&
        proofMatches(lanProof(device, nonce, code), frame['proof'])) {
      _issue(socket, ip);
      return;
    }
    if (type == 'lan_pair') {
      if (review == null ||
          _reviewing ||
          DateTime.now().isBefore(_nextReview)) {
        _reject();
      }
      final role = SessionRole.values.byName(frame['role']);
      if (role != SessionRole.control && role != SessionRole.view) _reject();
      final days = frame['days'];
      if (days is! int || !const [0, 1, 7, 30].contains(days)) _reject();
      final deadline = DateTime.now().add(_reviewTime);
      _reviewing = true;
      final key = exchange();
      LanReview? prompt;
      try {
        final hostKey = await key.open();
        final hostNonce = randomHex(32);
        socket.add(jsonEncode({
          'type': 'lan_pair_key',
          'public_key': hostKey,
          'nonce': hostNonce
        }));
        final reveal = await _receive(stream);
        if (_closed || reveal['type'] != 'lan_reveal') _reject();
        final commit = PairCommit(device, nonce, frame['public_key'],
            nonceHex(reveal['nonce']), role, days);
        if (!proofMatches(commit.digest, frame['commit'])) _reject();
        final keys = commit.finish(
            hostKey, hostNonce, await key.agree(commit.clientKey));
        if (_closed || !proofMatches(keys.derive('client'), reveal['proof'])) {
          _reject();
        }
        _nextReview = DateTime.now().add(const Duration(seconds: 15));
        socket.add(
            jsonEncode({'type': 'lan_review', 'proof': keys.derive('host')}));
        prompt = LanReview(ip, keys.sas, role, days, deadline);
        _liveReview = prompt;
        // After the client confirms first, a disconnect on their side still
        // cancels the request while the host is deciding. No additional frames
        // belong on this socket before the signed ticket.
        final cancelled = Completer<void>();
        final confirmed = _awaitFrame(stream, deadline).then<void>((confirm) {
          if (confirm['type'] != 'lan_confirm' ||
              !proofMatches(keys.derive('confirm'), confirm['proof'])) {
            _reject();
          }
          unawaited(stream.moveNext().then<void>((_) => cancelled.complete(),
              onError: (Object _) => cancelled.complete()));
        });
        await Future.any<void>([
          Future.wait<void>([_confirmed(review!, prompt), confirmed],
              eagerError: true),
          cancelled.future.then<void>((_) => _reject()),
        ]);
        if (_closed ||
            cancelled.isCompleted ||
            DateTime.now().isAfter(deadline)) {
          _reject();
        }
        LocalTrust? trust;
        if (days > 0) {
          final now = LocalTrust.now;
          trust = LocalTrust(
              id: keys.id,
              secret: keys.secret,
              device: device,
              endpoint: endpoint.address,
              peer: ip,
              days: days,
              expires: now + days * 86400,
              role: role,
              created: now);
          await vault.store(trust);
          if (_closed ||
              cancelled.isCompleted ||
              DateTime.now().isAfter(deadline)) {
            await vault.remove(trust.id);
            _reject();
          }
        }
        _issue(socket, ip, role: role, keys: keys, trust: trust);
        return;
      } finally {
        _reviewing = false;
        _liveReview = null;
        prompt?.end();
        await key.close();
      }
    }
    if (type == 'lan_trust' || type == 'lan_forget') {
      final trust = await vault.find(nonceHex(frame['trust_id']));
      if (_closed ||
          trust == null ||
          trust.role.name != frame['role'] ||
          trust.device != device ||
          trust.endpoint != endpoint.address ||
          trust.peer != ip ||
          !trust.valid) {
        _reject();
      }
      final keys = trust.resume(nonce, nonceHex(frame['nonce']));
      if (type == 'lan_forget' &&
          proofMatches(keys.derive('forget'), frame['proof'])) {
        await revoke(trust.id);
        socket.add(jsonEncode(
            {'type': 'lan_forgotten', 'proof': keys.derive('forgotten')}));
        return;
      }
      if (type == 'lan_trust' &&
          proofMatches(keys.derive('client'), frame['proof'])) {
        await vault.touch(trust);
        _issue(socket, ip, role: trust.role, keys: keys, trust: trust);
        return;
      }
    }
    if (_cooldown.length < 256) {
      _cooldown[ip] = DateTime.now().add(const Duration(seconds: 3));
    }
    _reject();
  }
}
