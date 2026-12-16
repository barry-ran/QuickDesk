import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import '../protocol/file_transfer.dart';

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
    bool Function() current,
  ) async {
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
      final id = manager.enqueueUpload(file.uri.pathSegments.last, path);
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
