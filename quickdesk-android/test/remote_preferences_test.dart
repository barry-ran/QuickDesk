import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/core/remote_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('remote preferences stay scoped and reject invalid quality values', () async {
    SharedPreferences.setMockInitialValues({});
    final initial = RemotePreferences('wss://host/', 'user', 'device')
      ..display = 'second'
      ..muted = true
      ..landscape = false
      ..framerate = 15
      ..bitrate = -100;
    await initial.save();
    final saved = RemotePreferences('wss://host', 'user', 'device');
    await saved.load();
    expect(saved.display, 'second');
    expect(saved.landscape, isFalse);
    expect(saved.muted, isTrue);
    expect(saved.framerate, 15);
    expect(saved.bitrate, isNull);
    saved.bitrate = 0;
    await saved.save();
    final automatic = RemotePreferences('wss://host', 'user', 'device');
    await automatic.load();
    expect(automatic.bitrate, 0);
    for (final other in [
      RemotePreferences('wss://host', 'else', 'device'),
      RemotePreferences('wss://host', 'user', 'other'),
      RemotePreferences('wss://other', 'user', 'device'),
    ]) {
      await other.load();
      expect(other.muted, isFalse);
      expect(other.display, isNull);
    }
  });
}
