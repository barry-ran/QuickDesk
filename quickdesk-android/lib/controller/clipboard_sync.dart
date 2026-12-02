/// Bidirectional text clipboard sync for the Flutter controller.
///
/// Do not poll the mobile clipboard. Read it once when the app resumes, or
/// when the user explicitly selects the toolbar's Send Clipboard action.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../protocol/datachannel_handler.dart';
import '../protocol/proto/protobuf_messages.dart';

class ClipboardSync with WidgetsBindingObserver {
  static const _wireMime = 'text/plain; charset=UTF-8';
  static const _maxBytes = 1024 * 1024;

  // The OS clipboard outlives a connection. Keep the origin marker across
  // reconnects or switching peers, and serialize writes from old/new pages.
  static String? _lastRemoteWrite;
  static Future<void>? _pendingWrite;
  static Future<void> Function()? _nextWrite;
  static int _writeRevision = 0;

  final DataChannelHandler dcHandler;
  StreamSubscription<ClipboardEventMsg>? _sub;
  String? _lastSent;
  bool _enabled = false;
  bool _foreground = false;
  int _session = 0;
  int _readRevision = 0;
  int _remoteRevision = 0;

  ClipboardSync(this.dcHandler);

  bool get _canSync => _enabled && _foreground && dcHandler.controlReady;

  void enable() {
    if (_enabled) return;
    _enabled = true;
    final session = ++_session;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    _sub = dcHandler.onClipboard.listen((event) {
      if (session == _session) _onRemoteClipboard(event);
    });
  }

  void disable() {
    if (!_enabled) return;
    _enabled = false;
    _session++;
    _readRevision++;
    _remoteRevision++;
    _lastSent = null;
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_sub?.cancel());
    _sub = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _readRevision++;
    _remoteRevision++;
    if (_foreground) unawaited(_pushLocalIfChanged());
  }

  /// Explicit user action may resend the same value.
  Future<void> syncNow() => _pushLocalIfChanged(force: true);

  Future<void> _pushLocalIfChanged({bool force = false}) async {
    if (!_canSync) return;
    final read = ++_readRevision;
    final write = _writeRevision;
    bool isCurrent() =>
        _canSync && read == _readRevision && write == _writeRevision;
    try {
      final pending = _pendingWrite;
      if (pending != null) await pending;
      if (!isCurrent()) return;

      final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
      if (!isCurrent() || text == null) return;
      if (text != _lastRemoteWrite) _lastRemoteWrite = null;
      if (text.isEmpty ||
          text.length > _maxBytes ||
          text.contains('\u0000') ||
          (!force && (text == _lastSent || text == _lastRemoteWrite))) {
        return;
      }
      final bytes = utf8.encode(text);
      if (bytes.length > _maxBytes) return;
      if (await dcHandler.sendClipboard(_wireMime, bytes) && isCurrent()) {
        _lastSent = text;
      }
    } catch (_) {
      // Some mobile platforms deny reads when their clipboard loses focus.
    }
  }

  void _onRemoteClipboard(ClipboardEventMsg event) {
    if (!_canSync ||
        !_isPlainUtf8(event.mimeType) ||
        event.data.isEmpty ||
        event.data.length > _maxBytes) {
      return;
    }
    final String text;
    try {
      text = utf8.decode(event.data);
    } on FormatException {
      return;
    }
    if (text.isEmpty || text.contains('\u0000')) return;

    _readRevision++;
    final remote = ++_remoteRevision;
    final write = ++_writeRevision;
    _nextWrite = () async {
      if (!_canSync || remote != _remoteRevision || write != _writeRevision) {
        return;
      }
      try {
        await Clipboard.setData(ClipboardData(text: text));
        // The platform write may complete just after disconnect, and its
        // contents still must not be forwarded by the next session.
        _lastRemoteWrite = text;
        _lastSent = null;
      } catch (_) {
        // A failed platform write is not a local clipboard change.
      }
    };

    // A burst while the platform call waits retains only the latest value.
    _pendingWrite ??= Future<void>.microtask(() async {
      while (true) {
        final apply = _nextWrite;
        if (apply == null) break;
        _nextWrite = null;
        await apply();
      }
      _pendingWrite = null;
    });
  }

  static bool _isPlainUtf8(String mime) {
    final parts = mime.toLowerCase().split(';');
    if (parts.first.trim() != 'text/plain') return false;
    if (parts.length == 1) return true;
    if (parts.length != 2) return false;
    final charset = parts[1].split('=');
    return charset.length == 2 &&
        charset.first.trim() == 'charset' &&
        charset.last.trim() == 'utf-8';
  }

  void dispose() => disable();
}
