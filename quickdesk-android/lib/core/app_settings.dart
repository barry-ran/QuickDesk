/// app_settings.dart - 全局设置（信令服务器地址 / API Key / 最近设备）
///
/// 主控端连接页与被控端 HostController 共用同一份服务器配置。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../account/account_service.dart';

const kDefaultSignalingUrl = 'wss://qdsignaling.quickcoder.cc';
const _kLegacyDefaultSignalingUrls = {
  'ws://qdsignaling.quickcoder.cc:8060',
  'wss://qd.quickcoder.cn',
};
const kBuildTimeApiKey = String.fromEnvironment('QUICKDESK_API_KEY');

class AppSettings {
  static final changes = ValueNotifier<int>(0);
  static const _kSignalingUrl = 'signaling_url';
  static const _kApiKey = 'api_key';
  static const _kLastDeviceId = 'last_device_id';
  static const _kRelayOnly = 'controller_relay_only';

  final String signalingUrl;
  final String apiKey;
  final String lastDeviceId;
  final bool relayOnly;

  AppSettings({
    required this.signalingUrl,
    required this.apiKey,
    required this.lastDeviceId,
    this.relayOnly = false,
  });

  /// API Key 为空时返回 null（API 客户端以 null 表示"未启用"）
  String? get apiKeyOrNull => apiKey.isEmpty ? null : apiKey;

  static String _keyFor(String url) =>
      'server_key_${sha256.convert(utf8.encode(url.trim().replaceFirst(RegExp(r'/+$'), '')))}';

  static Future<void> _storeKey(SharedPreferences prefs, AccountTokenStore secure,
      String key, String value) async {
    if (value.isNotEmpty) {
      await secure.write(key, value);
      if (await secure.read(key) != value) {
        throw const AccountException(0, 'SECURE_STORAGE', 'Could not save the API key.');
      }
    } else if (prefs.getBool(key) == true) {
      await secure.delete(key);
    }
    await prefs.setBool(key, value.isNotEmpty);
    await prefs.remove(_kApiKey);
  }

  static Future<AppSettings> load({AccountTokenStore secure = const SecureAccountTokenStore()}) async {
    final prefs = await SharedPreferences.getInstance();
    var signalingUrl = prefs.getString(_kSignalingUrl) ?? kDefaultSignalingUrl;
    if (_kLegacyDefaultSignalingUrls.contains(signalingUrl)) {
      signalingUrl = kDefaultSignalingUrl;
      await prefs.setString(_kSignalingUrl, signalingUrl);
    }
    final key = _keyFor(signalingUrl);
    final legacy = prefs.getString(_kApiKey);
    String apiKey;
    if (prefs.getBool(key) == true) {
      final saved = await secure.read(key);
      if (saved == null || saved.isEmpty) {
        throw const AccountException(0, 'SECURE_STORAGE', 'Could not access the saved API key.');
      }
      apiKey = saved;
    } else if (legacy != null) {
      await _storeKey(prefs, secure, key, legacy);
      apiKey = legacy;
    } else {
      apiKey = signalingUrl == kDefaultSignalingUrl && !prefs.containsKey(key)
          ? kBuildTimeApiKey : '';
    }
    return AppSettings(
      signalingUrl: signalingUrl,
      apiKey: apiKey,
      lastDeviceId: prefs.getString(_kLastDeviceId) ?? '',
      relayOnly: prefs.getBool(_kRelayOnly) ?? false,
    );
  }

  static Future<void> remember(String deviceId) async {
    if (RegExp(r'^\d{9}$').hasMatch(deviceId)) {
      await (await SharedPreferences.getInstance()).setString(_kLastDeviceId,deviceId);
    }
  }

  static Future<void> save({
    required String signalingUrl,
    required String apiKey,
    String? lastDeviceId,
    bool? relayOnly,
    AccountTokenStore secure = const SecureAccountTokenStore(),
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await _storeKey(prefs, secure, _keyFor(signalingUrl), apiKey.trim());
    await prefs.setString(_kSignalingUrl, signalingUrl.trim());
    if (relayOnly != null && !await prefs.setBool(_kRelayOnly, relayOnly)) {
      throw StateError('Could not save the relay preference');
    }
    changes.value++;
    if (lastDeviceId != null) {
      await prefs.setString(_kLastDeviceId, lastDeviceId.trim());
    }
  }

  static bool isSecureSignalingUrl(String value) {
    final uri = Uri.tryParse(value.trim());
    return uri != null && uri.scheme == 'wss' && uri.host.isNotEmpty &&
        uri.userInfo.isEmpty && !uri.hasQuery && !uri.hasFragment;
  }
}
