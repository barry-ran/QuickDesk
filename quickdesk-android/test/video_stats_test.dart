import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' show StatsReport;
import 'package:quickdesk_android/controller/remote/stats_panel.dart';
import 'package:quickdesk_android/controller/video_stats.dart';

List<StatsReport> reports(double timestamp, int? frames, int? bytes,
    {int ssrc = 1, double? rtt}) {
  return [
    StatsReport('video', 'inbound-rtp', timestamp, {
      'kind': 'video',
      'ssrc': ssrc,
      'framesDecoded': frames,
      'bytesReceived': bytes,
    }),
    StatsReport('pair', 'candidate-pair', timestamp, {
      'state': 'succeeded',
      'currentRoundTripTime': rtt,
    }),
  ];
}

void main() {
  testWidgets('按原生微秒时间戳计算速率，缺测与静止画面分开展示', (tester) async {
    var batch = reports(1000000, 100, 1000);
    late VideoStatsData sample;
    final collector = VideoStatsCollector(
      fetch: () async => batch,
      onUpdate: (data) => sample = data,
    );
    collector.start();
    addTearDown(collector.stop);
    await tester.pump();
    expect(sample.fps, isNull);
    expect(sample.bitrateKbps, isNull);
    expect(sample.measuredRttMs, isNull);
    expect(sample.measuredPacketsLost, isNull);
    expect(sample.rttMs, 0);
    expect(sample.packetsLost, 0);
    await tester.pumpWidget(MaterialApp(home: StatsPanel(data: sample)));
    expect(find.text('—'), findsNWidgets(13));
    batch = reports(2000000, 130, 126000, rtt: 0.042);
    await tester.pump(const Duration(seconds: 1));
    expect(sample.fps, 30);
    expect(sample.bitrateKbps, 1000);
    expect(sample.measuredRttMs, 42);
    batch = reports(3000000, 130, 126000);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(MaterialApp(home: StatsPanel(data: sample)));
    expect(find.text('0 fps'), findsOneWidget);
    expect(find.text('0 kbps'), findsOneWidget);
    expect(find.text('0 ms'), findsNothing);
    for (final next in [
      reports(4000000, 1, 20),
      reports(5000000, 3, 80, ssrc: 2),
      reports(5000000, 3, 80, ssrc: 2),
      reports(6000000, null, null, ssrc: 2),
      reports(7000000, 10, 100, ssrc: 2),
      <StatsReport>[],
    ]) {
      batch = next;
      await tester.pump(const Duration(seconds: 1));
      expect(sample.fps, isNull);
      expect(sample.bitrateKbps, isNull);
    }
    collector.stop();
  });

  testWidgets('重启采集后忽略上一次尚未完成的统计', (tester) async {
    final pending = Completer<List<StatsReport>>();
    final updates = <VideoStatsData>[];
    var started = false;
    final collector = VideoStatsCollector(
      fetch: () =>
          started ? Future.value(reports(2000000, 8, 80)) : pending.future,
      onUpdate: updates.add,
    );
    collector.start();
    collector.stop();
    started = true;
    collector.start();
    await tester.pump();
    pending.complete(reports(1000000, 1, 10));
    await tester.pump();
    collector.stop();
    expect(updates, hasLength(1));
    expect(updates.single.fps, isNull);
  });
}
