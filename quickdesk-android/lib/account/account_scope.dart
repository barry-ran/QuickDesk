import 'account_service.dart';
import 'device_service.dart';

/// The UI-owned active account only; never create a second token/session owner.
/// Consumers capture both this instance and its epoch, not the mutable pointer.
class AccountScope {
  static AccountService? current;
  static DeviceService? devices;
  static bool owns(String id, String signalingUrl, String? apiKey) {
    final account = current;
    final catalog = devices;
    return account != null && account.isLoggedIn && catalog != null &&
        identical(catalog.account, account) && account.signalingUrl == signalingUrl &&
        account.apiKey == apiKey && catalog.devices.any((row) =>
          row['device_id']==id && row['online']==true && row['logged_in']==true);
  }
}
