import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quickdesk_android/controller/clipboard_sync.dart';
import 'package:quickdesk_android/protocol/datachannel_handler.dart';
import 'package:quickdesk_android/protocol/proto/protobuf_messages.dart';

const _wireMime = 'text/plain; charset=UTF-8';

class _Channel extends DataChannelHandler {
  final events = StreamController<ClipboardEventMsg>.broadcast(sync: true);
  final sent = <(String, String)>[];
  bool connected = true;
  bool rejectSend = false;

  @override
  bool get controlReady => connected;

  @override
  Stream<ClipboardEventMsg> get onClipboard => events.stream;

  @override
  Future<bool> sendClipboard(String mimeType, Uint8List data) async {
    if (rejectSend) throw StateError('channel send failed');
    sent.add((mimeType, utf8.decode(data)));
    return true;
  }

  void receive(String text, [String mime = _wireMime]) =>
      receiveBytes(utf8.encode(text), mime);

  void receiveBytes(List<int> data, [String mime = _wireMime]) => events.add(
        ClipboardEventMsg(mimeType: mime, data: Uint8List.fromList(data)),
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late _Channel channel;
  late ClipboardSync sync;
  late List<String> writes;
  String? local;
  Future<Object?> Function(MethodCall)? intercept;

  Future<void> settle() => Future<void>.delayed(Duration.zero);
  Future<void> resume(ClipboardSync sync) async {
    sync.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await settle();
  }

  setUp(() {
    channel = _Channel();
    sync = ClipboardSync(channel)..enable();
    writes = [];
    local = null;
    intercept = null;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (intercept != null) return intercept!(call);
      if (call.method == 'Clipboard.getData') {
        return local == null ? null : {'text': local};
      }
      if (call.method == 'Clipboard.setData') {
        local = (call.arguments as Map<dynamic, dynamic>)['text'] as String;
        writes.add(local!);
        return null;
      }
      throw MissingPluginException(call.method);
    });
    sync.didChangeAppLifecycleState(AppLifecycleState.paused);
  });

  tearDown(() async {
    sync.dispose();
    await channel.events.close();
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  test('remote write does not echo on resume or switching peers', () async {
    await resume(sync);
    channel.receive('remote-origin', 'text/plain');
    await settle();
    expect(writes, ['remote-origin']);
    await resume(sync);
    expect(channel.sent, isEmpty);
    sync.disable();

    final nextChannel = _Channel();
    final next = ClipboardSync(nextChannel)..enable();
    addTearDown(() async {
      next.dispose();
      await nextChannel.events.close();
    });
    await resume(next);
    expect(nextChannel.sent, isEmpty);
    local = 'fresh local';
    await resume(next);
    expect(nextChannel.sent, [(_wireMime, 'fresh local')]);
    await next.syncNow();
    expect(nextChannel.sent, [
      (_wireMime, 'fresh local'),
      (_wireMime, 'fresh local'),
    ]);
  });

  test(
    'empty, malformed, oversize and non-plain payloads never write',
    () async {
      await resume(sync);
      local = 'keep';
      channel.receive('');
      channel.receive('html', 'text/html');
      channel.receive('charset', 'text/plain; charset=ISO-8859-1');
      channel.receive('embedded\u0000nul');
      channel.receiveBytes([0xff]);
      channel.receiveBytes(Uint8List(1024 * 1024 + 1));
      await settle();
      expect(local, 'keep');
      expect(writes, isEmpty);
    },
  );

  test('remote update wins over an earlier unfinished local read', () async {
    await resume(sync);
    final read = Completer<Object?>();
    intercept = (call) async {
      if (call.method == 'Clipboard.getData') return read.future;
      local = (call.arguments as Map<dynamic, dynamic>)['text'] as String;
      writes.add(local!);
      return null;
    };
    final push = sync.syncNow();
    channel.receive('new remote');
    await settle();
    read.complete({'text': 'old local'});
    await push;
    expect(writes, ['new remote']);
    expect(channel.sent, isEmpty);
  });

  test('a read finishing after disconnect is not sent', () async {
    await resume(sync);
    final read = Completer<Object?>();
    intercept = (_) => read.future;
    final push = sync.syncNow();
    sync.disable();
    sync.enable();
    read.complete({'text': 'old session'});
    await push;
    expect(channel.sent, isEmpty);
  });

  test('background events cannot overwrite local clipboard', () async {
    channel.receive('background');
    await settle();
    expect(writes, isEmpty);
    await resume(sync);
    channel.connected = false;
    channel.receive('closed channel');
    await settle();
    expect(writes, isEmpty);
  });

  test('queued remote writes do not outlive disable', () async {
    await resume(sync);
    final first = Completer<Object?>();
    intercept = (call) async {
      final text = (call.arguments as Map<dynamic, dynamic>)['text'] as String;
      writes.add(text);
      return first.future;
    };
    channel.receive('in flight');
    await settle();
    channel.receive('queued');
    sync.disable();
    first.complete(null);
    await settle();
    expect(writes, ['in flight']);
  });

  test('a burst retains only the latest pending remote write', () async {
    await resume(sync);
    final first = Completer<Object?>();
    intercept = (call) async {
      final text = (call.arguments as Map<dynamic, dynamic>)['text'] as String;
      writes.add(text);
      if (text == 'first') return first.future;
      local = text;
      return null;
    };
    channel.receive('first');
    await settle();
    for (var i = 0; i < 100; i++) {
      channel.receive('remote $i');
    }
    expect(writes, ['first']);
    first.complete(null);
    await settle();
    expect(writes, ['first', 'remote 99']);
  });

  test(
    'failed channel dispatch does not suppress the next real send',
    () async {
      local = 'not sent yet';
      channel.rejectSend = true;
      await resume(sync);
      expect(channel.sent, isEmpty);
      channel.rejectSend = false;
      await resume(sync);
      expect(channel.sent, [(_wireMime, 'not sent yet')]);
    },
  );

  test('platform write failure does not hide a genuine local copy', () async {
    await resume(sync);
    intercept = (call) async {
      if (call.method == 'Clipboard.setData') {
        throw PlatformException(code: 'focus');
      }
      return {'text': 'write denied'};
    };
    channel.receive('write denied');
    await settle();
    await resume(sync);
    expect(channel.sent, [(_wireMime, 'write denied')]);
  });
}
