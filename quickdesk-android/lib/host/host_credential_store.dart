/// host_credential_store.dart - 被控端设备凭据本地持久化
///
/// device_secret 仅在 provision 时返回一次，必须落盘复用；device_id 展示给
/// 主控方输入；access_code 由用户设置并同步到服务器。
///
/// 设备密钥和访问码均使用 Android Keystore 保护。旧版作用域内的访问码
/// 读取并校验迁移成功后才删除，设备 UUID 和 ID 仍保留在普通偏好设置中。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../account/account_service.dart';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/foundation.dart';

import '../core/rand_id.dart';

class HostCredentials {
  final String deviceUuid;
  final String? deviceId;
  final String? deviceSecret;
  final String? accessCode;
  final bool rotateAfterLast;
  final bool rotationPending;
  final bool uploadPending;

  HostCredentials({
    required this.deviceUuid,
    this.deviceId,
    this.deviceSecret,
    this.accessCode,
    this.rotateAfterLast = false,
    this.rotationPending = false,
    this.uploadPending = false,
  });

  bool get isProvisioned =>
      deviceId != null &&
      deviceId!.isNotEmpty &&
      deviceSecret != null &&
      deviceSecret!.isNotEmpty;
}

class HostCredentialStore {
  final AccountTokenStore secure;
  final String scope;
  static final changes = ValueNotifier<int>(0);

  HostCredentialStore({
    required String signalingUrl,
    String? apiKey,
    AccountTokenStore? secure,
  }) : secure = secure ?? const SecureAccountTokenStore(),
       scope = scopeFor(signalingUrl, apiKey);

  /// No migration: legacy host credentials have no trustworthy server origin.
  /// A fresh UUID prevents provisioning the old device on another server.
  static String scopeFor(String url, String? apiKey) {
    final uri = Uri.parse(url.trim());
    final base = uri
        .replace(
          scheme: uri.scheme == 'wss'
              ? 'https'
              : uri.scheme == 'ws'
              ? 'http'
              : uri.scheme,
        )
        .toString()
        .replaceFirst(RegExp(r'/+$'), '');
    return 'host_v2_${sha256.convert(utf8.encode('$base\n${apiKey ?? ''}'))}';
  }

  String get _kUuid => '${scope}_uuid';
  String get _kDeviceId => '${scope}_id';
  String get _kDeviceSecret => '${scope}_secret';
  String get _kAccessCode => '${scope}_access_code';

  Future<HostCredentials> load() async {
    final prefs = await SharedPreferences.getInstance();
    var uuid = prefs.getString(_kUuid);
    if (uuid == null || uuid.isEmpty) {
      uuid = generateUuidV4();
      await prefs.setString(_kUuid, uuid);
    }

    // Fail closed: a Keystore error must not silently reprovision an existing host.
    String? secret;
    String? code;
    try {
      secret = await secure.read(_kDeviceSecret);
      if ((prefs.getString(_kDeviceId)?.isNotEmpty == true) !=
          (secret?.isNotEmpty == true)) {
        throw StateError('Incomplete device identity');
      }
      code = await secure.read(_kAccessCode);
      final previous = prefs.getString(_kAccessCode);
      if (previous != null && previous.isNotEmpty) {
        if (code == null || code.isEmpty) {
          await _writeCode(previous);
          code = previous;
        }
        await prefs.remove(_kAccessCode);
      }
    } catch (_) {
      throw const AccountException(
        0,
        'SECURE_STORAGE',
        'Unable to read host credentials securely.',
      );
    }

    return HostCredentials(
      deviceUuid: uuid,
      deviceId: prefs.getString(_kDeviceId),
      deviceSecret: secret,
      accessCode: code,
      rotateAfterLast: prefs.getBool('${scope}_rotate_after_last') ?? false,
      rotationPending: prefs.getBool('${scope}_rotation_pending') ?? false,
      uploadPending: prefs.getBool('${scope}_upload_pending') ?? false,
    );
  }

  Future<void> saveProvision({
    required String deviceId,
    required String deviceSecret,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await secure.write(_kDeviceSecret, deviceSecret);
    if (await secure.read(_kDeviceSecret) != deviceSecret) {
      throw StateError('Host credential write failed');
    }
    // 注册成功后如果应用退出，下次仍需同步原访问码，不主动轮换。
    await prefs.setBool('${scope}_upload_pending', true);
    await prefs.setString(_kDeviceId, deviceId);
    changes.value++;
  }

  Future<void> setRotation(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('${scope}_rotate_after_last',enabled);
  }

  Future<void> markRotationPending() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('${scope}_rotation_pending',true);
  }

  Future<void> saveAccessCode(String accessCode) async {
    await _writeCode(accessCode);
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kAccessCode);
    await prefs.remove('${scope}_rotation_pending');
    await prefs.remove('${scope}_upload_pending');
    changes.value++;
  }

  Future<void> _writeCode(String value) async {
    await secure.write(_kAccessCode, value);
    if (await secure.read(_kAccessCode) != value) {
      throw const AccountException(0, 'SECURE_STORAGE', 'Unable to save credentials securely.');
    }
  }

  /// 生成一个随机 6 位数字访问码
  static String generateAccessCode({String? previous}) {
    String next;
    do {
      next = randomDigits(6);
    } while (next==previous);
    return next;
  }
}
