/// video_stats.dart - 连接性能统计采集
///
/// 对照 WebClient/js/ui/video-stats.js：周期性 getStats，从 inbound-rtp(video)、
/// candidate-pair、local/remote-candidate 报告里算出分辨率/编码/帧率/码率/RTT/
/// 丢包/路由类型，供远程页的统计叠层展示。
library;

import 'dart:async';

import 'package:flutter_webrtc/flutter_webrtc.dart';

class VideoStatsData {
  String resolution = '—';
  String codec = '—';
  String decoder = '—';
  int? fps;
  int? bitrateKbps;
  int? measuredRttMs;
  double? jitterMs;
  int? measuredPacketsLost;
  int? framesDropped;

  // 文件传输节流沿用原有的数值接口，统计面板单独区分未采样和零。
  int get rttMs => measuredRttMs ?? 0;
  int get packetsLost => measuredPacketsLost ?? 0;

  String routeType = '—'; // P2P (Direct) / P2P (STUN) / Relay (TURN)
  String protocol = '—';
  String localAddr = '—';
  String remoteAddr = '—';
}

class VideoStatsCollector {
  final Future<List<StatsReport>> Function() fetch;
  final void Function(VideoStatsData data) onUpdate;

  Timer? _timer;
  StatsReport? _previousVideo;
  Timer? _fetching;

  VideoStatsCollector({required this.fetch, required this.onUpdate});

  void start() {
    if (_timer != null) return;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
    _tick();
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _previousVideo = null;
  }

  bool get running => _timer != null;

  Future<void> _tick() async {
    final timer = _timer;
    if (timer == null || _fetching == timer) return;
    _fetching = timer;
    List<StatsReport> reports;
    try {
      reports = await fetch();
    } catch (_) {
      // Native stats can disappear while a peer or file session closes.
      reports = [];
    } finally {
      if (_fetching == timer) _fetching = null;
    }
    if (_timer != timer) return;

    final byId = <String, StatsReport>{};
    for (final r in reports) {
      byId[r.id] = r;
    }

    final data = VideoStatsData();

    StatsReport? video;
    Map<dynamic, dynamic>? candidatePair;

    for (final r in reports) {
      final v = r.values;
      final kind = (v['kind'] ?? v['mediaType'])?.toString();
      if (r.type == 'inbound-rtp' && kind == 'video') {
        video = r;
      }
      if (r.type == 'candidate-pair' && (v['state'] == 'succeeded')) {
        if (candidatePair == null || v['nominated'] == true) {
          candidatePair = v;
        }
      }
    }

    final previous = _previousVideo;
    _previousVideo = video;
    if (video != null) {
      final inboundVideo = video.values;
      final w = _int(inboundVideo['frameWidth']);
      final h = _int(inboundVideo['frameHeight']);
      if (w != null && w > 0 && h != null && h > 0) data.resolution = '$w × $h';
      data.framesDropped = _int(inboundVideo['framesDropped']);
      data.measuredPacketsLost = _int(inboundVideo['packetsLost']);
      final jitter = _double(inboundVideo['jitter']);
      if (jitter != null && jitter >= 0) data.jitterMs = jitter * 1000;
      data.decoder = (inboundVideo['decoderImplementation'] ?? '—').toString();

      final codecId = inboundVideo['codecId']?.toString();
      if (codecId != null && byId[codecId] != null) {
        data.codec = (byId[codecId]!.values['mimeType'] ?? '—').toString();
      }

      if (previous != null &&
          previous.id == video.id &&
          previous.values['ssrc'] == inboundVideo['ssrc']) {
        // flutter_webrtc 原生插件传递 timestamp_us，浏览器的时间戳才是毫秒。
        final seconds = (video.timestamp - previous.timestamp) /
            Duration.microsecondsPerSecond;
        if (seconds.isFinite && seconds > 0) {
          int? rate(String key, double scale) {
            final current = _int(inboundVideo[key]);
            final before = _int(previous.values[key]);
            if (current == null ||
                before == null ||
                before < 0 ||
                current < before) {
              return null;
            }
            return ((current - before) * scale / seconds).round();
          }

          data.fps = rate('framesDecoded', 1);
          data.bitrateKbps = rate('bytesReceived', 8 / 1000);
        }
      }
    }

    if (candidatePair != null) {
      final rtt = _double(candidatePair['currentRoundTripTime']);
      if (rtt != null && rtt >= 0) data.measuredRttMs = (rtt * 1000).round();
      final localId = candidatePair['localCandidateId']?.toString();
      final remoteId = candidatePair['remoteCandidateId']?.toString();
      final local = localId != null ? byId[localId]?.values : null;
      final remote = remoteId != null ? byId[remoteId]?.values : null;
      final localType = local?['candidateType']?.toString() ?? '';
      final remoteType = remote?['candidateType']?.toString() ?? '';
      data.routeType = _routeLabel(localType, remoteType);
      data.protocol = (local?['protocol'] ?? '—').toString().toUpperCase();
      if (local != null) {
        data.localAddr = '${_addr(local)} ($localType)';
      }
      if (remote != null) {
        data.remoteAddr = '${_addr(remote)} ($remoteType)';
      }
    }

    onUpdate(data);
  }

  String _routeLabel(String localType, String remoteType) {
    if (localType == 'relay' || remoteType == 'relay') return 'Relay (TURN)';
    if (localType == 'srflx' ||
        localType == 'prflx' ||
        remoteType == 'srflx' ||
        remoteType == 'prflx') {
      return 'P2P (STUN)';
    }
    if (localType == 'host' && remoteType == 'host') return 'P2P (Direct)';
    return '—';
  }

  String _addr(Map<dynamic, dynamic> c) {
    final addr = (c['address'] ?? c['ip'])?.toString();
    final port = c['port'];
    if (addr == null || addr.isEmpty) return '—';
    return port != null ? '$addr:$port' : addr;
  }

  int? _int(Object? v) {
    if (v is int) return v;
    if (v is double && v.isFinite) return v.round();
    return v is String ? int.tryParse(v) : null;
  }

  double? _double(Object? v) {
    final value = v is num ? v.toDouble() : double.tryParse(v.toString());
    return value != null && value.isFinite ? value : null;
  }
}
