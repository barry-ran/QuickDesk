import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/protocol/file_transfer.dart';

void main() {
  test('new losses and latency shrink upload window, recovery is gradual', () {
    final pacing = UploadPacing();
    final normal = pacing.highWater;
    expect(pacing.gap, Duration.zero);
    pacing.observe(60, 100);
    expect(pacing.highWater, normal);
    pacing.observe(62, 110);
    expect(pacing.highWater, normal ~/ 2);
    for (var i = 0; i < 8; i++) {
      pacing.observe(210, 110);
    }
    expect(pacing.highWater, 8192);
    expect(pacing.gap, const Duration(milliseconds: 32));
    for (var i = 0; i < 2; i++) {
      pacing.observe(60, 110);
    }
    expect(pacing.highWater, 8192);
    pacing.observe(60, 110);
    expect(pacing.highWater, 16384);
  });
}
