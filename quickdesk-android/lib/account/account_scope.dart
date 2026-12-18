import 'package:flutter/foundation.dart';

import 'account_service.dart';
import 'device_service.dart';

/// The UI-owned active account only; never create a second token/session owner.
/// Consumers capture both this instance and its epoch, not the mutable pointer.
class AccountScope {
  static AccountService? _current;
  static AccountService? get current => _current;
  static final profile = ValueNotifier<(AccountService?, int?, Object?)>(
    (null, null, null),
  );

  static set current(AccountService? value) {
    _current?.removeListener(_syncProfile);
    _current = value;
    value?.addListener(_syncProfile);
    _syncProfile();
  }

  static void _syncProfile() {
    final account = current;
    profile.value = (
      account,
      account?.sessionEpoch,
      account?.isLoggedIn == true ? account!.user['id'] : null,
    );
  }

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
