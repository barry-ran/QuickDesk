import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A per-server, per-account, per-device whitelist. Credentials, session roles,
/// control permissions and remote resolution changes are never restored.
class RemotePreferences {
  RemotePreferences(String url, String account, String device)
      : key = 'desktop.v1.${sha256.convert(utf8.encode(jsonEncode([
          url.trim().replaceFirst(RegExp(r'/+$'), ''), account, device,
        ])))}';

  final String key;
  bool muted = false;
  bool landscape = true;
  int? framerate;
  int? bitrate;
  String? display;

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final data = jsonDecode(prefs.getString(key) ?? '{}');
      if (data is! Map) return;
      muted = data['muted'] == true;
      landscape = data['landscape'] != false;
      if ([5, 15, 30, 60].contains(data['fps'])) framerate = data['fps'] as int;
      if (data['bps'] is int && (data['bps'] as int) >= 0 &&
          (data['bps'] as int) <= 104857600) {
        bitrate = data['bps'] as int;
      }
      if (data['display'] is String) display = data['display'] as String;
    } catch (_) {
      // Missing or damaged optional settings cannot prevent connecting.
    }
  }

  Future<void> save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, jsonEncode({
        'muted': muted, 'landscape': landscape, 'display': display,
        'fps': framerate, 'bps': bitrate,
      }));
    } catch (_) {
      // The current session continues with in-memory settings.
    }
  }
}
