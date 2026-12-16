import 'package:flutter_test/flutter_test.dart';

import 'package:quickdesk_android/api/device_access.dart';
import 'package:quickdesk_android/api/signaling_api.dart';
import 'package:quickdesk_android/account/account_service.dart';
import 'package:quickdesk_android/protocol/session_access.dart';

class Vault implements AccountTokenStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

class FakeAccess extends DeviceAccess {
  FakeAccess({String server = 'wss://example.test', AccountTokenStore? vault})
      : super(server, '123456789', storage: vault ?? Vault());
  final calls = <(String, String, Object?, String?)>[];
  Payload response = {};
  int failure = 0;
  @override
  Future<Payload> requestJson(String method, String path,
      {Object? body,
      String? bearer,
      Duration timeout = const Duration(seconds: 10)}) async {
    calls.add((method, path, body, bearer));
    if (failure != 0) throw SignalingApiException(failure, 'UNKNOWN', '');
    return response;
  }
}

const flags = {
  'online': true,
  'version': 2,
  'host_supported': true,
  'access_code_enabled': true,
  'password_set': true,
  'allow_requests': true
};
final caps = AccessCapabilities.from(flags);
final expiry =
    DateTime.now().add(const Duration(minutes: 1)).toUtc().toIso8601String();
final grant = {
  'session_code': 'QDI1-${'fe' * 13}',
  'invite_role': 'view',
  'signal_token': 'signal',
  'expires_at': expiry
};
final trust = {
  'id': 'a' * 64,
  'secret': 'QDT1-${'b' * 64}',
  'role': 'view',
  'expires_at': expiry
};

void main() {
  test('only missing API or explicit legacy host with enabled code qualifies',
      () async {
    final api = FakeAccess();
    for (final failure in [401, 403, 409, 429, 500, 503]) {
      api.failure = failure;
      await expectLater(
          api.capabilities(), throwsA(isA<SignalingApiException>()));
    }
    for (final failure in [404, 405, 501]) {
      api.failure = failure;
      expect((await api.capabilities()).legacy, isTrue);
    }
    api.failure = 0;
    await expectLater(api.capabilities(), throwsFormatException);
    api.response = {...flags, 'host_supported': false};
    expect((await api.capabilities()).legacy, isFalse);
    api.response['legacy_host'] = true;
    expect((await api.capabilities()).legacyAccount,isFalse);
    api.response['legacy_account']=true;
    expect((await api.capabilities()).legacyAccount,isTrue);
    expect((await api.capabilities()).legacy, isTrue);
    api.response['access_code_enabled'] = false;
    expect((await api.capabilities()).legacyAccount,isFalse);
    expect((await api.capabilities()).legacy, isFalse);
  });
  test('password gets one token with matching role, no verify fallback',
      () async {
    final api = FakeAccess()..response = grant;
    final ticket = await api.signIn(caps, SessionRole.view, password: '安全密码１２');
    expect(ticket.token, 'signal');
    expect(api.calls.single.$2, '/v1/devices/123456789/access/connect');
    await expectLater(
        api.signIn(caps, SessionRole.control, password: 'Password123'),
        throwsFormatException);
    expect(validPassword('a1' * 37), isFalse);
    expect(validPassword('a1\n3456789'), isFalse);
    expect(validPassword('1234567890'), isFalse);
    expect(validPassword('QDL1-${'a' * 32}'), isFalse);
  });
  test('insecure servers and unavailable actions never receive secrets',
      () async {
    final api = FakeAccess(server: 'ws://example.test');
    await expectLater(
        api.signIn(caps, SessionRole.view, password: 'Password123'),
        throwsA(isA<SignalingApiException>()));
    await expectLater(
        api.policy('secret'), throwsA(isA<SignalingApiException>()));
    expect(api.calls, isEmpty);
    final safe = FakeAccess();
    await expectLater(
        safe.signIn(const AccessCapabilities.legacy(), SessionRole.view,
            password: 'Password123'),
        throwsFormatException);
    expect(safe.calls, isEmpty);
  });
  test(
      'poll and trust secret rotation are scoped to endpoint and constrained by role',
      () async {
    final vault = Vault();
    final api = FakeAccess(vault: vault)
      ..response = {'id': 'req', 'poll_token': 'poll', 'expires_at': expiry};
    final request = await api.requestApproval(caps, SessionRole.view, 7);
    api.response = {'status': 'pending'};
    expect(await api.poll(request), isNull);
    api.response = {...grant, 'status': 'approved', 'trust': trust};
    expect(await api.poll(request, active: () => false), isNull);
    expect(vault.values, isEmpty);
    expect((await api.poll(request))!.role, SessionRole.view);
    expect(api.calls.last.$3, {'poll_token': 'poll'});
    final saved = (await api.savedTrust())!;
    expect(saved.secret, 'QDT1-${'b' * 64}');
    expect(
        await FakeAccess(server: 'wss://other.test', vault: vault).savedTrust(),
        isNull);
    await expectLater(api.signIn(caps, SessionRole.control, trust: saved),
        throwsFormatException);
    api.response = {
      ...grant,
      'trust': {...trust, 'secret': 'QDT1-${'c' * 64}'}
    };
    await api.signIn(caps, SessionRole.view, trust: saved);
    expect((await api.savedTrust())!.secret, 'QDT1-${'c' * 64}');
    await api.forget();
    expect(vault.values, isEmpty);
    await api.cancel(request);
    expect(api.calls.last.$2, endsWith('/requests/req/cancel'));
  });
  test(
      'host preserves unrelated settings and cannot overgrant trust or accept file',
      () async {
    final api = FakeAccess()..response = flags;
    await api.policy('device-secret', requests: true);
    expect(api.calls.single.$3, {'allow_requests': true});
    expect(api.calls.single.$4, 'device-secret');
    final row = {'id': 'r', 'trust_days': 1, 'role': 'control'};
    await expectLater(api.decide('device-secret', row, allow: true, days: 7),
        throwsFormatException);
    await expectLater(
        api.decide('device-secret', {...row, 'role': 'file'}, allow: true),
        throwsFormatException);
    await api.decide('device-secret', row, allow: true);
    expect(api.calls.last.$3, {'allow': true, 'trust_days': 0});
  });
}
