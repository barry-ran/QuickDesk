import '../account/account_service.dart';
import '../core/rand_id.dart';

/// LAN identity survives app restarts. The host code is retained only by opt-in.
class LanStorage {
  final AccountTokenStore secure;
  const LanStorage({this.secure = const SecureAccountTokenStore()});
  static const _identity = 'lan_v1_identity';
  static const _retained = 'lan_v1_host_code';

  Future<String> device() async {
    final existing = await secure.read(_identity);
    if (existing != null && RegExp(r'^\d{9}$').hasMatch(existing)) {
      return existing;
    }
    final id = '1${randomDigits(8)}';
    await _save(_identity, id);
    return id;
  }

  Future<bool> get retained async => await secure.read(_retained) != null;

  Future<String> code({required bool keep, bool rotate = false}) async {
    final previous = await secure.read(_retained);
    if (keep &&
        previous != null &&
        !rotate &&
        RegExp(r'^QDL1-[a-f0-9]{32}$').hasMatch(previous)) {
      return previous;
    }
    final value = 'QDL1-${randomHex(32)}';
    if (keep) {
      await _save(_retained, value);
    } else if (previous != null) {
      await secure.delete(_retained);
      if (await secure.read(_retained) != null) {
        throw const AccountException(
            0, 'SECURE_STORAGE', 'Could not clear LAN credential');
      }
    }
    return value;
  }

  Future<void> _save(String key, String value) async {
    await secure.write(key, value);
    if (await secure.read(key) != value) {
      throw const AccountException(
          0, 'SECURE_STORAGE', 'Could not save LAN credential');
    }
  }
}
