import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:quickdesk_android/account/account_service.dart';
import 'package:quickdesk_android/core/app_settings.dart';
import 'package:quickdesk_android/host/host_credential_store.dart';

class MemorySecrets implements AccountTokenStore {
  final values = <String, String>{};
  bool fail = false;
  @override
  Future<String?> read(String key) async {
    if (fail) throw StateError('Keystore unavailable');
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    if (fail) throw StateError('Keystore unavailable');
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('moves scoped codes and API keys only after secure read-back', () async {
    final secrets = MemorySecrets();
    const url = 'wss://a.example';
    final store = HostCredentialStore(signalingUrl: url, secure: secrets);
    final oldKey = '${store.scope}_access_code';
    SharedPreferences.setMockInitialValues({
      oldKey: '654321', 'signaling_url': url, 'api_key': 'original-key',
    });
    final prefs = await SharedPreferences.getInstance();
    secrets.fail = true;
    await expectLater(store.load(), throwsA(isA<AccountException>()));
    await expectLater(AppSettings.load(secure: secrets), throwsStateError);
    expect(prefs.getString(oldKey), '654321');
    expect(prefs.getString('api_key'), 'original-key');
    secrets.fail = false;
    expect((await store.load()).accessCode, '654321');
    expect((await AppSettings.load(secure: secrets)).apiKey, 'original-key');
    expect(prefs.containsKey(oldKey), isFalse);
    expect(prefs.containsKey('api_key'), isFalse);
    expect((await store.load()).accessCode, '654321');
    await AppSettings.save(signalingUrl: 'wss://other.example', apiKey: '', secure: secrets);
    expect((await AppSettings.load(secure: secrets)).apiKey, isEmpty);
  });
  test(
    'host identity/secret/code are isolated by canonical server and API key',
    () async {
      final secrets = MemorySecrets();
      HostCredentialStore store(String url, [String? key]) =>
          HostCredentialStore(signalingUrl: url, apiKey: key, secure: secrets);
      final a = store('wss://a.example/');
      final uuid = (await a.load()).deviceUuid;
      await a.saveProvision(deviceId: '123', deviceSecret: 'secret-A');
      await a.saveAccessCode('654321');
      final restored = await store('https://a.example').load();
      expect(restored.deviceUuid, uuid);
      expect(restored.deviceSecret, 'secret-A');
      expect(restored.accessCode, '654321');
      for (final other in [
        store('wss://b.example'),
        store('wss://a.example', 'other-key'),
      ]) {
        final credentials = await other.load();
        expect(credentials.deviceUuid, isNot(uuid));
        expect(credentials.isProvisioned, isFalse);
        expect(credentials.deviceSecret, isNull);
        expect(credentials.accessCode, isNull);
      }
    },
  );
  test('legacy unscoped identity and secret are never adopted', () async {
    SharedPreferences.setMockInitialValues({
      'host_device_uuid': 'legacy-uuid',
      'host_device_id': 'legacy-id',
      'host_access_code': 'legacy-code',
    });
    final secrets = MemorySecrets()
      ..values['host_device_secret'] = 'legacy-secret';
    final credentials = await HostCredentialStore(
      signalingUrl: 'https://a.example',
      secure: secrets,
    ).load();
    expect(credentials.deviceUuid, isNot('legacy-uuid'));
    expect(credentials.deviceId, isNull);
    expect(credentials.deviceSecret, isNull);
    expect(credentials.accessCode, isNull);
    expect(secrets.values, {'host_device_secret': 'legacy-secret'});
  });
  test(
    'secure storage read failure fails closed rather than reprovisioning',
    () async {
      final secrets = MemorySecrets()..fail = true;
      final store = HostCredentialStore(
        signalingUrl: 'https://a.example',
        secure: secrets,
      );
      await expectLater(store.load(), throwsA(isA<AccountException>()));
    },
  );
  test('failed secret write never publishes device ID', () async {
    final secrets = MemorySecrets()..fail = true;
    final store = HostCredentialStore(
      signalingUrl: 'https://a.example',
      secure: secrets,
    );
    await expectLater(
      store.saveProvision(deviceId: '123', deviceSecret: 'secret'),
      throwsStateError,
    );
    secrets.fail = false;
    expect((await store.load()).deviceId, isNull);
  });
}
