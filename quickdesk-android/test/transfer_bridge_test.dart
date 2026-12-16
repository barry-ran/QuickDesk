import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/controller/transfer_bridge.dart';

void main() {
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
