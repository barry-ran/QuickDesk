import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/controller/transfer_bridge.dart';

void main() {
  test('ordered PNG chunks reconstruct, a gap or duplicate cannot publish', () {
    final image = Uint8List(120000);
    image.setAll(0, [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82]);
    ByteData.sublistView(image)..setUint32(16, 320)..setUint32(20, 240);
    final parts = PngSequence.split(image).toList();
    expect(parts.map((part) => part.data.length), [49152, 49152, 21696]);
    final receiver = PngSequence();
    expect(receiver.receive(parts[0]), isNull);
    expect(receiver.receive(parts[2]), isNull);
    expect(receiver.receive(parts[1]), isNull);
    for (final part in parts.take(2)) {
      expect(receiver.receive(part), isNull);
    }
    expect(receiver.receive(parts.last), image);
    expect(receiver.receive(parts.last), isNull);
  });
  test('PNG header, dimensions and transfer size are bounded before native copy', () {
    Uint8List png(int width, int height, [int length = 64]) {
      final bytes = Uint8List(length);
      bytes.setAll(0, [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82]);
      ByteData.sublistView(bytes)..setUint32(16, width)..setUint32(20, height);
      return bytes;
    }
    expect(TransferBridge.validImage(png(1920, 1080)), isTrue);
    expect(TransferBridge.validImage(png(0, 120)), isFalse);
    expect(TransferBridge.validImage(png(1920, 1080, 4194305)), isFalse);
    expect(TransferBridge.validImage(png(8192, 8192)), isFalse);
    expect(TransferBridge.validImage(Uint8List(52)), isFalse);
  });
}
