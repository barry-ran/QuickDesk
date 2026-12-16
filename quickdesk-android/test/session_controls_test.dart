import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/protocol/proto/protobuf_messages.dart';

void main() {
  test('video state and ordered refresh markers are distinct control messages', () {
    for (final enable in [true, false]) {
      final message = decodeControlMessage(encodeControlMessage(videoEnabled: enable));
      expect(message.videoEnabled, enable);
      expect(message.extension, isNull);
    }
    for (final type in ['qd-wall-sync', 'qd-wall-ack', 'qd-wall-refresh']) {
      final marker = decodeControlMessage(encodeControlMessage(extension: (type, '42')));
      expect(marker.extension, (type, '42'));
      expect(marker.videoEnabled, isNull);
    }
  });
}
