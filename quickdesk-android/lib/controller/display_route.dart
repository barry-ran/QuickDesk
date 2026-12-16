import '../protocol/proto/protobuf_messages.dart';

/// A monitor index is meaningful only within one layout. Preserve the stream
/// identity across reordering and use a primary fallback only on removal.
class DisplayRoute {
  DisplayRoute(VideoLayoutMsg layout, String? previous) {
    final seen = <String>{};
    displays = [
      for (final display in layout.videoTracks)
        if ((display.mediaStreamId ?? '').isNotEmpty &&
            seen.add(display.mediaStreamId!))
          display,
    ];
    var selected = displays.indexWhere((d) => d.mediaStreamId == previous);
    if (selected < 0 && layout.primaryScreenId != null) {
      selected = displays.indexWhere(
        (d) => d.screenId == layout.primaryScreenId,
      );
    }
    index = selected < 0 ? 0 : selected;
  }

  late final List<VideoTrackLayout> displays;
  late final int index;

  /// Never put another monitor's pixels under the selected name and origin.
  static T? resolve<T>(Map<String, T> videos, String? selected) {
    if (selected != null) return videos[selected];
    return videos.length == 1 ? videos.values.single : null;
  }
}
