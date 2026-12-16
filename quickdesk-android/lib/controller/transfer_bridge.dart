import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import '../protocol/file_transfer.dart';
import '../protocol/proto/protobuf_messages.dart';

/// One ordered sequence per session. A gap, changed total or a new clipboard
/// item discards the prior partial image.
class PngSequence {
  static const chunk = 49152;
  static const limit = 4 * 1024 * 1024;
  static final _pattern = RegExp(r'^image/png;qd-part=([1-9][0-9]?)/([1-9][0-9]?)$');
  final _bytes = BytesBuilder();
  int _received = 0;
  int _count = 0;

  static Iterable<ClipboardEventMsg> split(Uint8List bytes) sync* {
    if (!TransferBridge.validImage(bytes)) return;
    final count = (bytes.length + chunk - 1) ~/ chunk;
    for (var i = 0; i < count; i++) {
      yield ClipboardEventMsg(
        mimeType: count == 1 ? 'image/png' : 'image/png;qd-part=${i+1}/$count',
        data: Uint8List.sublistView(bytes, i * chunk, i + 1 == count ? null : (i + 1) * chunk),
      );
    }
  }

  void clear() {
    _bytes.clear();
    _received = _count = 0;
  }

  Uint8List? receive(ClipboardEventMsg event) {
    final match = _pattern.firstMatch(event.mimeType);
    if (match == null) {
      clear();
      return event.mimeType == 'image/png' && TransferBridge.validImage(event.data)
          ? event.data : null;
    }
    final index = int.parse(match[1]!);
    final count = int.parse(match[2]!);
    if (index == 1) {
      clear();
      _count = count;
    }
    if (count != _count || index != _received + 1 || count > 86 || index > count ||
        event.data.isEmpty || event.data.length > chunk ||
        (index < count && event.data.length != chunk) ||
        _bytes.length + event.data.length > limit) {
      clear();
      return null;
    }
    _bytes.add(event.data);
    _received++;
    if (index < count) return null;
    final image = _bytes.takeBytes();
    clear();
    return TransferBridge.validImage(image) ? image : null;
  }
}

class TransferBridge {
  static const _channel = MethodChannel('quickdesk/transfer');

  static bool validImage(Uint8List bytes) {
    if (bytes.length < 33 || bytes.length > 4 * 1024 * 1024) return false;
    const prefix = [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82];
    for (var i = 0; i < prefix.length; i++) {
      if (bytes[i] != prefix[i]) return false;
    }
    final header = ByteData.sublistView(bytes);
    final w = header.getUint32(16);
    final h = header.getUint32(20);
    return w > 0 && h > 0 && w <= 8192 && h <= 8192 && w * h <= 16777216;
  }

  static Future<Uint8List?> readPng() async {
    final result = await _channel.invokeMethod<Uint8List>('readPng');
    return result != null && validImage(result) ? result : null;
  }

  static Future<bool> copyPng(Uint8List bytes) async =>
      validImage(bytes) && await _channel.invokeMethod<bool>('copyPng', bytes) == true;

  static Future<bool> uploadFolder(
    FileTransferManager manager,
    bool Function() current, {
    RemoteDirectory? destination,
  }) async {
    final path = await _channel.invokeMethod<String>('chooseFolder');
    if (path == null) return false;
    final file = File(path);
    Future<void> discard() async {
      try {
        await file.delete();
      } on FileSystemException {
        // The system can reclaim a cache file before queue cleanup.
      }
    }
    if (!current()) {
      await discard();
      return false;
    }
    try {
      final id = manager.enqueueUpload(file.uri.pathSegments.last, path,
          destination: destination);
      void complete() {
        if (manager.tasks.any((task) => task.id == id && !task.finished)) return;
        manager.removeListener(complete);
        discard();
      }
      manager.addListener(complete);
      complete();
      return true;
    } catch (_) {
      await discard();
      rethrow;
    }
  }
}
