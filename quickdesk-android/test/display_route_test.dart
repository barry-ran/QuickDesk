import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/controller/display_route.dart';
import 'package:quickdesk_android/protocol/proto/protobuf_messages.dart';

void main() {
  test('a late display never falls through to someone else’s pixels', () {
    expect(DisplayRoute.resolve({'A': 1}, 'B'), isNull);
    expect(DisplayRoute.resolve({'A': 1, 'B': 2}, 'B'), 2);
    expect(DisplayRoute.resolve({'A': 1, 'B': 2}, null), isNull);
    expect(DisplayRoute.resolve({'A': 1}, null), 1);
  });
  test(
    'selection follows the stream through reordered and missing monitors',
    () {
      final layout = VideoLayoutMsg()..primaryScreenId = 2;
      layout.videoTracks.addAll([
        VideoTrackLayout(),
        VideoTrackLayout()
          ..mediaStreamId = 'A'
          ..screenId = 1,
        VideoTrackLayout()
          ..mediaStreamId = 'B'
          ..screenId = 2
          ..positionX = -1400,
      ]);
      final route = DisplayRoute(layout, 'gone');
      expect(route.displays[route.index].positionX, -1400);
      expect(DisplayRoute(layout, 'A').index, 0);
      layout.videoTracks.insert(0, layout.videoTracks.removeLast());
      expect(DisplayRoute(layout, 'A').index, 1);
    },
  );
}
