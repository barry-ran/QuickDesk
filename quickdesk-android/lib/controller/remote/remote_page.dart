/// remote_page.dart - 远程桌面页
///
/// 视频渲染（RTCVideoRenderer）+ 触控板输入 + 虚拟键盘；
/// 工具条 / 统计面板 / 文件传输弹层见同目录组件。
library;

import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:path_provider/path_provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../api/signaling_api.dart';
import '../../account/connection_log.dart';
import '../../core/geometry.dart';
import '../../core/remote_preferences.dart';
import '../../account/account_scope.dart';
import '../../l10n/app_strings.dart';
import '../../protocol/client_session.dart';
import '../../protocol/signaling/lan.dart';
import '../../protocol/file_transfer.dart';
import '../../protocol/session_access.dart';
import '../../protocol/proto/protobuf_messages.dart';
import '../clipboard_sync.dart';
import '../connection_store.dart';
import '../display_route.dart';
import '../keycode_mapper.dart';
import '../touch_input.dart';
import '../transfer_bridge.dart';
import '../touch_pointer_router.dart';
import '../remote_text_input.dart';
import '../video_stats.dart';
import 'cursor_painter.dart';
import 'remote_toolbar.dart';
import 'remote_files.dart';
import 'remote_keyboard.dart';
import 'quality_sheet.dart';
import 'stats_panel.dart';
import 'transfer_sheet.dart';

class RemotePage extends StatefulWidget {
  final String signalingUrl;
  final LanGrant? lan;
  final String deviceId;
  final String accessCode;
  final String signalToken;
  final List<IceServerEntry> iceServers;
  final bool relayOnly;
  final ConnectionLogAttempt? connectionLog;
  final SessionRole initialRole;
  final bool invitation;
  final bool restricted;

  const RemotePage({
    super.key,
    required this.signalingUrl,
    this.lan,
    required this.deviceId,
    required this.accessCode,
    required this.signalToken,
    required this.iceServers,
    this.relayOnly = false,
    this.connectionLog,
    this.initialRole = SessionRole.control,
    this.invitation = false,
    this.restricted = false,
  });

  @override
  State<RemotePage> createState() => _RemotePageState();
}

class _RemotePageState extends State<RemotePage> with WidgetsBindingObserver {
  late final ClientSession _session;
  late final SessionAccess _access;
  Timer? _capabilityTimer;
  bool get _canInput => _state == SessionState.connected && _foreground && _firstFrame && _rendererReady && _access.input;
  late final TouchInputController _touch;
  late final TouchPointerRouter _pointerRouter;
  RTCVideoRenderer _renderer = RTCVideoRenderer();
  int _generation = 0;
  MediaStream? _boundStream;
  String? _boundTrack;

  SessionState _state = SessionState.idle;
  String _statusText = '';
  bool _rendererReady = false;
  final _textInputCtrl = TextEditingController();
  late final RemoteTextInputRelay _textRelay;
  final _textFocus = FocusNode();
  bool _keyboardVisible = false;
  bool _imeWasVisible = false;
  final List<StreamSubscription> _subs = [];

  // 多显示器
  List<VideoTrackLayout> _displays = [];
  int _activeDisplayIndex = 0;
  String? _selectedStreamId;

  // 剪贴板同步
  ClipboardSync? _clipboard;
  Uint8List? _pendingImage;
  final _images = PngSequence();
  bool _sendingImage = false;
  bool get _png => _canInput && _hostCaps.split(' ').contains('qd-clipboard-png');
  final ConnectionStore _history = ConnectionStore();
  bool _historyRecorded = false;

  // 性能统计
  VideoStatsCollector? _stats;
  VideoStatsData? _statsData;
  bool _statsVisible = false;

  // 文件传输
  FileTransferManager? _fileTransfer;
  String _hostCaps = '';

  bool _firstFrame = false;
  Timer? _firstFrameTimeout;
  bool _waitingTooLong = false;
  bool _foreground = true;
  int _videoRevision = 0;
  bool _audioMuted = false;
  bool get _fileOnly => widget.initialRole == SessionRole.file;

  /// true = 横屏锁定；false = 竖屏锁定。进入远程页默认横屏（桌面被控更合适）。
  bool _landscape = true;
  RemotePreferences? _preferences;
  bool _qualityRestored = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _statusText = L10n.t('remote.connecting');
    _session = ClientSession(
      signalingUrl: widget.signalingUrl,
      lan: widget.lan,
      iceServers: widget.iceServers,
      relayOnly: widget.relayOnly,
    );
    _access = SessionAccess(widget.initialRole, locked: widget.restricted || _fileOnly);
    _audioMuted = _fileOnly;
    _session.dcHandler.inputAllowed = false;
    _session.dcHandler.clipboardAllowed = false;
    _textRelay = RemoteTextInputRelay(_textInputCtrl, (text) {
      if (_canInput) {
        _session.dcHandler.sendTextEvent(text);
      }
    }, () => _sendControlKey(0x2a));
    _touch = TouchInputController(_session.dcHandler);
    _pointerRouter = TouchPointerRouter(_touch);
    _textFocus.addListener(() {
      if (!_textFocus.hasFocus) _cancelAllInput();
    });
    _touch.onCursorMoved = () {
      if (mounted) setState(() {});
    };
    _touch.onTransformChanged = () {
      if (mounted) setState(() {});
    };
    _init();
  }

  Future<void> _applyOrientation() async {
    await SystemChrome.setPreferredOrientations(
      _landscape
          ? const [
              DeviceOrientation.landscapeLeft,
              DeviceOrientation.landscapeRight,
            ]
          : const [
              DeviceOrientation.portraitUp,
              DeviceOrientation.portraitDown,
            ],
    );
    // 沉浸式：横屏时少占一点边距
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  Future<void> _toggleOrientation() async {
    _cancelAllInput();
    setState(() => _landscape = !_landscape);
    _preferences?.landscape = _landscape;
    unawaited(_preferences?.save());
    await _applyOrientation();
  }

  Future<void> _restoreOrientation() async {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
  }

  Future<void> _init() async {
    if (!_fileOnly && !widget.invitation) {
      final account = AccountScope.current;
      final prefs = RemotePreferences(widget.signalingUrl,
          account != null && account.isLoggedIn && account.signalingWsUrl == widget.signalingUrl
              ? account.user['id']?.toString() ?? account.username : '',
          widget.deviceId);
      await prefs.load();
      if (!mounted) return;
      _preferences = prefs;
      _landscape = prefs.landscape;
      _audioMuted = prefs.muted;
      _selectedStreamId = prefs.display;
    }
    if (!_fileOnly) _applyOrientation();
    WakelockPlus.enable();

    _subs.add(
      _session.onStateChange.listen((s) {
        if (!mounted) return;
        setState(() {
          _state = s;
          _statusText = switch (s) {
            SessionState.connecting => L10n.t('remote.stateConnecting'),
            SessionState.initiating => L10n.t('remote.stateInitiating'),
            SessionState.accepting => L10n.t('remote.stateAccepting'),
            SessionState.authenticating => L10n.t('remote.stateAuthenticating'),
            SessionState.connected => '',
            SessionState.failed => L10n.t(switch (_session.failureReason) {
              'SIGNAL_TIMEOUT' || 'SIGNAL_CLOSED' || 'SIGNAL_FAILED' => 'remote.signalFailed',
              'NO_RESPONSE' => 'remote.noAnswer',
              'SEND_TIMEOUT' => 'remote.sendFailed',
              'AUTH_TIMEOUT' || 'TOKEN_INVALID' || 'AUTH_INVALID' => 'remote.authFailed',
              'ICE_FAILED' => 'remote.iceFailed',
              'TURN_UNAVAILABLE' => 'remote.turnUnavailable',
              'TURN_FAILED' => 'remote.turnFailed',
              'PEER_DISCONNECTED' || 'HOST_OFFLINE' => 'connect.errHostOffline',
              'SERVICE_UNAVAILABLE' || 'PRESENCE_UNAVAILABLE' => 'connect.unavailable',
              _ => 'remote.stateFailed',
            }),
            SessionState.closed => L10n.t('remote.stateClosed'),
            _ => '',
          };
        });
        if (s != SessionState.connected) {
          _cancelAllInput();
          _clipboard?.dispose();
          _clipboard = null;
        }
        if (s == SessionState.closed || s == SessionState.failed) {
          _fileTransfer?.dispose();
          _fileTransfer = null;
        }
        if (s == SessionState.failed) {
          if (_session.failureReason == 'HOST_OFFLINE' && widget.lan == null) {
            unawaited(AccountScope.devices?.reconcile());
          }
          unawaited(
            widget.connectionLog?.finish(failureCode: _session.failureReason ?? 'SESSION_FAILED'),
          );
        }
        if (s == SessionState.closed) {
          unawaited(widget.connectionLog?.finish());
        }
        if (s == SessionState.connected) {
          widget.connectionLog?.connected();
          _onConnected();
          _watchFirstFrame();
        }
        if (s == SessionState.closed && mounted) {
          Navigator.of(context).maybePop();
        }
      }),
    );

    // 新流到达 → 刷新渲染
    _subs.add(_session.onRemoteStreamsChanged.listen((_) => _applyStream()));

    // control 通道就绪后发送初始配置（对照 remote-main.js _sendInitialConfig）
    _subs.add(
      _session.dcHandler.onControlReady.listen((_) {
        final browse = _fileOnly ? 'quickdeskFileBrowserV1 qd-folder-archive ' : '';
        _session.dcHandler.sendCapabilities('${browse}qd-clipboard-png fileTransfer qd-wall-ack ${_access.capabilities}');
        _capabilityTimer?.cancel();
        _capabilityTimer = Timer(const Duration(seconds: 5), () {
          if (!mounted || _access.negotiated != null) return;
          _access.hostCapabilities('');
          _applyAccess();
        });
        _syncVideo();
        _session.setAudioMuted(_audioMuted);
      }),
    );

    // 记录 host 能力（用于判断是否支持文件传输）
    _subs.add(
      _session.dcHandler.onCapabilities.listen((caps) {
        if (!mounted) return;
        _hostCaps = caps;
        _access.hostCapabilities(caps);
        _applyAccess();
        _syncVideo();
      }),
    );

    _subs.add(_session.dcHandler.onClipboard.listen((event) {
      if (!mounted || !_png) return;
      final image = _images.receive(event);
      if (image != null || _pendingImage != null) setState(() => _pendingImage = image);
    }));

    _subs.add(_session.dcHandler.onVideoLayout.listen(_onVideoLayout));
    _subs.add(_session.dcHandler.onExtension.listen((event) {
      if (!mounted) return;
      if (event.$1 == 'qd-session-role') {
        _access.acknowledge(event.$2);
        _applyAccess();
      }
      if (!_fileOnly && _foreground && event == ('qd-wall-ack', '$_videoRevision') &&
          !_firstFrame && _videoRevision > 0) {
        _session.dcHandler.sendExtension('qd-wall-refresh', event.$2);
      }
    }));

    try {
      await _session.connect(
        widget.deviceId,
        widget.accessCode,
        widget.signalToken,
      );
    } catch (_) {
      unawaited(widget.connectionLog?.finish(failureCode: _session.failureReason ?? 'SESSION_FAILED'));
      // 状态流里已处理
    }
  }

  void _showQuality() {
    _cancelAllInput();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) => QualitySheet(
        canRequest: _canInput && _session.dcHandler.controlReady &&
            canRequestDesktopQuality(_hostCaps),
        muted: _audioMuted,
        bitrate: _preferences?.bitrate,
        framerate: _preferences?.framerate,
        onMute: (value) {
          _audioMuted = value;
          _preferences?.muted = value;
          unawaited(_preferences?.save());
          _session.setAudioMuted(value);
        },
        onFramerate: (value) {
          _session.dcHandler.sendTargetFramerate(value);
          _preferences?.framerate = value;
          unawaited(_preferences?.save());
        },
        onBitrate: (value) {
          _session.dcHandler.sendPreferredMinBitrate(value);
          _preferences?.bitrate = value;
          unawaited(_preferences?.save());
        },
        onResolution: (width, height) =>
            _session.dcHandler.sendClientResolution(
          ClientResolutionMsg(
            width,
            height,
            screenId: _displays.isEmpty
                ? null
                : _displays[_activeDisplayIndex].screenId,
          ),
        ),
      ),
    );
  }

  void _onConnected() {
    // 记录连接历史（一次）
    if (!_historyRecorded && !widget.invitation) {
      _historyRecorded = true;
      _history.recordConnection(widget.deviceId);
    }
    _applyAccess();
  }

  bool get _supportsFileTransfer => _state == SessionState.connected &&
      _access.files && _hostCaps.split(' ').contains('fileTransfer');

  void _applyAccess() {
    if (!mounted) return;
    final controlling = _state == SessionState.connected && _access.input;
    _session.dcHandler.inputAllowed = _canInput;
    _session.dcHandler.clipboardAllowed = controlling;
    if (controlling && !_qualityRestored && _foreground &&
        _session.dcHandler.controlReady && canRequestDesktopQuality(_hostCaps)) {
      _qualityRestored = true;
      final fps = _preferences?.framerate;
      final bps = _preferences?.bitrate;
      if (fps != null) _session.dcHandler.sendTargetFramerate(fps);
      if (bps != null) _session.dcHandler.sendPreferredMinBitrate(bps);
    }
    if (controlling) {
      _clipboard ??= ClipboardSync(_session.dcHandler)..enable();
    } else {
      _pendingImage = null;
      _images.clear();
      _clipboard?.dispose();
      _clipboard = null;
      if (_keyboardVisible) _toggleKeyboard();
    }
    if (_supportsFileTransfer) {
      _fileTransfer ??= FileTransferManager(() => _session.peerConnection!)
        ..addListener(_updateStats);
      final caps = _hostCaps.split(' ');
      if (_fileOnly && _access.granted == SessionRole.file &&
          caps.contains('quickdeskFileBrowserV1')) {
        _fileTransfer!.enableBrowser(folders: caps.contains('qd-folder-archive'));
      }
    } else {
      _fileTransfer?.dispose();
      _fileTransfer = null;
    }
    setState(() {});
  }

  void _toggleRole() {
    final next = _access.requested == SessionRole.control ? SessionRole.view : SessionRole.control;
    _cancelAllInput();
    if (!_access.request(next)) return;
    _applyAccess();
    if (_access.negotiated == true) {
      _session.dcHandler.sendExtension('qd-session-role', next.name);
    }
  }

  bool _transferSheetOpen = false;

  Future<void> _imageAction({required bool send}) async {
    if (!_png || _sendingImage) return;
    _sendingImage = true;
    var ok = false;
    try {
      final bytes = send ? await TransferBridge.readPng() : _pendingImage;
      if (!mounted || !_png) return;
      if (bytes != null) {
        if (send) {
          for (final part in PngSequence.split(bytes)) {
            if (!_png || !mounted) return;
            ok = await _session.dcHandler.sendClipboard(part.mimeType, part.data);
            if (!ok) break;
          }
        } else {
          ok = await TransferBridge.copyPng(bytes);
        }
      }
    } catch (_) {
      ok = false;
    } finally {
      _sendingImage = false;
    }
    if (!mounted || !_png) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
      L10n.t(ok ? (send ? 'file.pngSent' : 'file.pngCopied') : 'file.pngError'))));
  }

  Future<void> _sendFolder() async {
    final manager = _fileTransfer;
    if (!_supportsFileTransfer || manager == null) return;
    final destination = manager.browser?.directory;
    if (manager.browser != null && destination?.isRoot != false) return;
    bool current() => mounted && manager == _fileTransfer && _supportsFileTransfer &&
        manager.browser?.directory == destination;
    try {
      if (await TransferBridge.uploadFolder(manager, current, destination: destination) && current()) {
        _showTransferProgress(manager);
      }
    } catch (_) {
      if (!mounted || !current()) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(L10n.t('file.folderError'))));
    }
  }

  Future<void> _pickAndUpload() async {
    final manager = _fileTransfer;
    if (manager == null || _state != SessionState.connected) return;
    final destination = manager.browser?.directory;
    if (manager.browser != null && destination?.isRoot != false) return;
    try {
      final result = await FilePicker.platform.pickFiles(
        withData: false,
        allowMultiple: true,
      );
      if (!mounted ||
          manager != _fileTransfer ||
          manager.browser?.directory != destination ||
          _state != SessionState.connected ||
          result == null) {
        return;
      }
      for (final picked in result.files) {
        if (picked.path == null) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(L10n.t('file.unavailable'))));
          continue;
        }
        manager.enqueueUpload(picked.name, picked.path!, destination: destination);
      }
      if (manager.tasks.isNotEmpty) _showTransferProgress(manager);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${L10n.t('file.failed')}: $error')),
        );
      }
    }
  }

  Future<void> _downloadSelection(List<RemoteEntry> entries) async {
    final manager = _fileTransfer;
    final browser = manager?.browser;
    if (manager == null || browser == null || !_supportsFileTransfer) return;
    final directory = browser.directory;
    try {
      final path = await _downloadDir();
      if (!mounted || manager != _fileTransfer || browser.directory != directory ||
          !_supportsFileTransfer) {
        return;
      }
      browser.download(entries, path);
      _showTransferProgress(manager);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(L10n.t('file.selectionFailed'))));
      }
    }
  }

  Future<void> _startDownload() async {
    final manager = _fileTransfer;
    if (manager == null || _state != SessionState.connected) return;
    try {
      final dir = await _downloadDir();
      if (!mounted ||
          manager != _fileTransfer ||
          _state != SessionState.connected) {
        return;
      }
      manager.enqueueDownload(dir);
      _showTransferProgress(manager);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${L10n.t('file.failed')}: $error')),
        );
      }
    }
  }

  Future<String> _downloadDir() async {
    // App-specific external storage; this is not the public Downloads folder.
    try {
      final ext = await getExternalStorageDirectory();
      if (ext != null) {
        final downloads = Directory(
          '${ext.path}${Platform.pathSeparator}QuickDesk',
        );
        if (!downloads.existsSync()) downloads.createSync(recursive: true);
        return downloads.path;
      }
    } catch (_) {}
    final docs = await getApplicationDocumentsDirectory();
    return docs.path;
  }

  void _showTransferProgress(FileTransferManager manager) {
    if (_transferSheetOpen) return;
    _transferSheetOpen = true;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => TransferSheet(manager: manager),
    ).whenComplete(() => _transferSheetOpen = false);
  }

  void _toggleStats() {
    setState(() => _statsVisible = !_statsVisible);
    _updateStats();
  }

  void _updateStats() {
    final uploading = !_fileOnly && (_fileTransfer?.tasks.any(
        (task) => !task.download && !task.finished) ?? false);
    if (_statsVisible || uploading) {
      _stats ??= VideoStatsCollector(
        fetch: _session.getStats,
        onUpdate: (d) {
          if (!mounted) return;
          _fileTransfer?.pacing.observe(d.rttMs, d.packetsLost);
          if (_statsVisible) setState(() => _statsData = d);
        },
      );
      _stats!.start();
    } else {
      _stats?.stop();
    }
  }

  // ==================== 多显示器 ====================

  void _onVideoLayout(VideoLayoutMsg layout) {
    final route = DisplayRoute(layout, _selectedStreamId);
    _displays = route.displays;
    if (_displays.isEmpty) {
      _selectedStreamId = null;
      _activeDisplayIndex = 0;
      _cancelAllInput();
      _applyStream();
      return;
    }
    _selectDisplay(route.index);
  }

  void _selectDisplay(int index) {
    if (index < 0 || index >= _displays.length) return;
    final display = _displays[index];
    _cancelAllInput();
    if (_selectedStreamId != display.mediaStreamId) _touch.resetZoom();
    _selectedStreamId = display.mediaStreamId;
    _activeDisplayIndex = index;
    _applyStream();
    if (mounted) setState(() {});
  }

  void _syncGeometry() {
    final display = _displays.isEmpty ? null : _displays[_activeDisplayIndex];
    final w = display?.width ?? 0;
    final h = display?.height ?? 0;
    _touch.setRemoteDisplay(
      w > 0 && h > 0 ? w : _renderer.videoWidth.toInt(),
      w > 0 && h > 0 ? h : _renderer.videoHeight.toInt(),
      originX: display?.positionX ?? 0,
      originY: display?.positionY ?? 0,
    );
  }

  // Each bind owns a texture and callbacks. Old tracks cannot dismiss the
  // waiting overlay or update the selected monitor's coordinate system.
  Future<void> _applyStream({bool force = false}) async {
    if (!mounted) return;
    if (_fileOnly) return;
    final stream = _foreground
        ? DisplayRoute.resolve(_session.remoteStreams, _selectedStreamId)
        : null;
    final tracks = stream?.getVideoTracks();
    final track = tracks == null || tracks.isEmpty ? null : tracks.first;
    if (!force && identical(stream, _boundStream) && track?.id == _boundTrack) {
      if (_firstFrame) _syncGeometry();
      return;
    }
    final generation = ++_generation;
    bool current() => mounted && generation == _generation;
    _cancelAllInput();
    _boundStream = stream;
    _boundTrack = track?.id;
    final old = _renderer;
    final hadRenderer = _rendererReady;
    setState(() {
      _firstFrame = false;
      _rendererReady = false;
      _session.dcHandler.inputAllowed = false;
    });
    _watchFirstFrame();
    if (hadRenderer) await old.dispose();
    if (!current() || stream == null || track == null) return;
    final renderer = RTCVideoRenderer();
    try {
      await renderer.initialize();
      if (!current()) {
        await renderer.dispose();
        return;
      }
      void presented() {
        if (!current() || renderer.videoWidth <= 0 || renderer.videoHeight <= 0) return;
        _syncGeometry();
        _firstFrame = true;
        _firstFrameTimeout?.cancel();
        _applyAccess();
      }
      _renderer = renderer;
      renderer.onFirstFrameRendered = presented;
      renderer.onResize = presented;
      await renderer.setSrcObject(stream: stream, trackId: track.id);
      if (!current()) {
        await renderer.dispose();
        return;
      }
      _rendererReady = true;
      _applyAccess();
    } catch (_) {
      await renderer.dispose();
      if (current()) {
        _boundStream = null;
        _boundTrack = null;
        setState(() => _firstFrame = false);
      }
    }
  }

  // ==================== 键盘 ====================

  void _toggleKeyboard() {
    _cancelAllInput();
    _touch.setKeyboardMode(!_keyboardVisible);
    setState(() => _keyboardVisible = !_keyboardVisible);
    if (_keyboardVisible) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _keyboardVisible) _textFocus.requestFocus();
      });
    } else {
      _textFocus.unfocus();
    }
  }

  /// 软键盘按键 → USB HID keycode 注入；可打印字符走 TextEvent
  final Set<int> _pressedKeys = {};

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (!_canInput) return KeyEventResult.ignored;
    final releasedUsb = KeycodeMapper.logicalToUsb(event.logicalKey);
    if (event is KeyUpEvent &&
        releasedUsb != null &&
        _pressedKeys.remove(releasedUsb)) {
      _session.dcHandler.sendKeyEvent(
        KeyEventMsg(pressed: false, usbKeycode: releasedUsb),
      );
      return KeyEventResult.handled;
    }
    // Printable hardware keys belong to TextField/IME, not both channels.
    final composing = _textInputCtrl.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    final shortcut = HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isAltPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    if (!shortcut &&
        event.character != null &&
        event.character!.isNotEmpty &&
        event.logicalKey != LogicalKeyboardKey.enter) {
      return KeyEventResult.ignored;
    }
    final usb = KeycodeMapper.logicalToUsb(event.logicalKey);
    if (usb == null) return KeyEventResult.ignored;

    if (event is KeyDownEvent) {
      _pressedKeys.add(usb);
      _session.dcHandler.sendKeyEvent(
        KeyEventMsg(pressed: true, usbKeycode: usb),
      );
    } else if (event is KeyUpEvent) {
      if (!_pressedKeys.remove(usb)) return KeyEventResult.ignored;
      _session.dcHandler.sendKeyEvent(
        KeyEventMsg(pressed: false, usbKeycode: usb),
      );
    }
    return KeyEventResult.handled;
  }

  void _sendControlKey(int usage) {
    if (!_canInput) return;
    _cancelAllInput();
    final usb = 0x070000 | usage;
    _session.dcHandler.sendKeyEvent(
      KeyEventMsg(pressed: true, usbKeycode: usb),
    );
    _session.dcHandler.sendKeyEvent(
      KeyEventMsg(pressed: false, usbKeycode: usb),
    );
  }

  void _cancelAllInput() {
    _cancelTouchInput();
    for (final usb in _pressedKeys) {
      _session.dcHandler.sendKeyEvent(
        KeyEventMsg(pressed: false, usbKeycode: usb),
      );
    }
    _pressedKeys.clear();
  }

  void _watchFirstFrame() {
    _firstFrameTimeout?.cancel();
    _waitingTooLong = false;
    if (_fileOnly || !_foreground || _firstFrame || _state != SessionState.connected) return;
    _firstFrameTimeout = Timer(const Duration(seconds: 12), () {
      if (!mounted || _firstFrame || _state != SessionState.connected) return;
      setState(() => _waitingTooLong = true);
    });
  }

  void _syncVideo() {
    if (!_session.dcHandler.controlReady) return;
    _session.dcHandler.sendVideoEnabled(_foreground && !_fileOnly);
    if (_hostCaps.split(' ').contains('qd-wall-ack')) {
      _videoRevision = _videoRevision % 0x7fffffff + 1;
      _session.dcHandler.sendExtension('qd-wall-sync', '$_videoRevision');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (!active) _cancelAllInput();
    if (_foreground == active) return;
    _foreground = active;
    if (!active) _images.clear();
    _applyStream(force: true);
    _syncVideo();
  }

  @override
  void didChangeMetrics() {
    _cancelAllInput();
    final views = WidgetsBinding.instance.platformDispatcher.views;
    if (views.isEmpty) return;
    final visible = views.first.viewInsets.bottom > 0;
    final dismissed = _imeWasVisible && !visible;
    _imeWasVisible = visible;
    if (dismissed && _keyboardVisible) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _keyboardVisible && !_imeWasVisible) {
          _textFocus.unfocus();
          _touch.setKeyboardMode(false);
          setState(() => _keyboardVisible = false);
        }
      });
    }
  }

  void _showGestureHelp() {
    _cancelAllInput();
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(L10n.t('remote.gestureHelp')),
        content: SingleChildScrollView(
          child: Text(L10n.t('remote.gestureInstructions')),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(MaterialLocalizations.of(context).closeButtonLabel),
          ),
        ],
      ),
    );
  }

  // ==================== 触控 ====================

  void _cancelTouchInput() => _pointerRouter.cancel();

  Widget _transferPage(BuildContext context) {
    final waiting = _state != SessionState.connected;
    final manager = _fileTransfer;
    if (!waiting && manager != null && manager.browser != null) {
      return RemoteFiles(
        device: widget.deviceId,
        manager: manager,
        onUpload: _pickAndUpload,
        onFolder: _sendFolder,
        onDownload: _downloadSelection,
        onTransfers: () => _showTransferProgress(manager),
      );
    }
    return Scaffold(
      appBar: AppBar(title: Text(L10n.t('file.transfer'))),
      body: SafeArea(child: ListView(padding: const EdgeInsets.all(20), children: [
        Text(widget.deviceId, style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        Text(waiting ? _statusText : _access.denied
            ? L10n.t('remote.denied') : _access.granted == null
            ? L10n.t('remote.requesting') : manager == null
            ? L10n.t('file.unsupported') : L10n.t('file.private')),
        const SizedBox(height: 20),
        if (!waiting && manager != null) ...[
          FilledButton.icon(onPressed: _pickAndUpload,
              icon: const Icon(Icons.file_upload_outlined), label: Text(L10n.t('file.upload'))),
          OutlinedButton.icon(onPressed: _sendFolder, icon: const Icon(Icons.folder_zip_outlined),
              label: Text(L10n.t('file.folder'))),
          OutlinedButton.icon(onPressed: _startDownload,
              icon: const Icon(Icons.file_download_outlined), label: Text(L10n.t('file.download'))),
          ListenableBuilder(listenable: manager, builder: (context, _) => ListTile(
            leading: const Icon(Icons.swap_vert),
            title: Text(L10n.t('file.transfers')),
            trailing: Text('${manager.tasks.length}'),
            onTap: () => _showTransferProgress(manager),
          )),
        ],
        TextButton(onPressed: () => Navigator.maybePop(context),
            child: Text(L10n.t('remote.disconnect'))),
      ])),
    );
  }

  // ==================== UI ====================

  @override
  Widget build(BuildContext context) {
    final connected = _state == SessionState.connected;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (_keyboardVisible) {
          _toggleKeyboard();
          return;
        }
        _cancelAllInput();
        await _session.disconnect();
        if (context.mounted) Navigator.of(context).pop();
      },
      child: _fileOnly ? _transferPage(context) : Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: Stack(
                  children: [
                    // 视频画面：捏合缩放 / 平移由 TouchInputController 驱动
                    if (_rendererReady)
                      Positioned.fill(
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            _touch.setViewportSize(
                              constraints.maxWidth,
                              constraints.maxHeight,
                            );
                            return Listener(
                              onPointerDown: _canInput ? _pointerRouter.down : null,
                              onPointerHover: _canInput ? _pointerRouter.hover : null,
                              onPointerSignal: _canInput ? _pointerRouter.signal : null,
                              onPointerMove: _pointerRouter.move,
                              onPointerUp: _pointerRouter.up,
                              onPointerCancel: _pointerRouter.cancelPointer,
                              behavior: HitTestBehavior.opaque,
                              child: ClipRect(
                                child: Transform(
                                  transform: _touch.buildTransformMatrix(),
                                  child: _buildRemoteVideo(),
                                ),
                              ),
                            );
                          },
                        ),
                      ),

                    // 已连接但还没收到远程画面时的提示
                    if (connected && !_firstFrame)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: Container(
                            color: Colors.black,
                            alignment: Alignment.center,
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const CircularProgressIndicator(),
                                const SizedBox(height: 20),
                                Text(
                                  L10n.t(_waitingTooLong ? 'remote.videoTimeout' : 'remote.waitingFrame'),
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontSize: 15,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),

                    // 虚拟光标（随画布缩放平移）
                    if (connected && _firstFrame && _touch.remoteWidth > 0)
                      _buildVirtualCursor(context),

                    // 左键按住提示
                    if (connected &&
                        (_touch.leftButtonHeld || _touch.dragArmed))
                      Positioned(
                        left: 12,
                        bottom: 12,
                        child: Material(
                          color: Colors.orange.withValues(alpha: 0.85),
                          borderRadius: BorderRadius.circular(8),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            child: Text(
                              L10n.t(
                                _touch.dragArmed
                                    ? 'remote.dragArmed'
                                    : 'remote.leftHold',
                              ),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ),
                      ),

                    // 连接状态遮罩
                    if (!connected && _state != SessionState.closed)
                      Positioned.fill(
                        child: Container(
                          color: Colors.black87,
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              if (_state != SessionState.failed)
                                const CircularProgressIndicator(),
                              const SizedBox(height: 24),
                              Text(
                                _statusText,
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 16,
                                ),
                              ),
                              if (_state == SessionState.failed) ...[
                                const SizedBox(height: 24),
                                FilledButton(
                                  onPressed: () => Navigator.of(context).pop(),
                                  child: Text(L10n.t('common.back')),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),

                    // 性能统计叠层
                    if (connected && _statsVisible)
                      Positioned(
                        top: 56,
                        right: 8,
                        child: StatsPanel(data: _statsData),
                      ),
                  ],
                ),
              ),
              if (connected && !_access.input)
                Material(
                  color: Colors.black87,
                  child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Text(L10n.t(_access.denied ? 'remote.denied' :
                        _access.granted == null ? 'remote.requesting' : 'remote.view'),
                        style: const TextStyle(color: Colors.white)),
                    if (!_access.locked && _access.requested == SessionRole.view &&
                        _access.negotiated != null)
                      TextButton(onPressed: _toggleRole, child: Text(L10n.t('remote.control'))),
                  ]),
                ),
              if (connected && !_keyboardVisible)
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: RemoteToolbar(
                    canControl: _canInput,
                    onToggleRole: _access.locked || _access.negotiated == null ||
                        (_fileTransfer?.tasks.any((task) => !task.finished) ?? false)
                        ? null : _toggleRole,
                    displays: _displays,
                    activeDisplayIndex: _activeDisplayIndex,
                    landscape: _landscape,
                    zoomed: _touch.isZoomed,
                    keyboardVisible: _keyboardVisible,
                    statsVisible: _statsVisible,
                    supportsFileTransfer: _supportsFileTransfer,
                    onSelectDisplay: (index) {
                      _selectDisplay(index);
                      _preferences?.display = _selectedStreamId;
                      unawaited(_preferences?.save());
                    },
                    onToggleOrientation: _toggleOrientation,
                    onResetZoom: () {
                      _cancelAllInput();
                      _touch.resetZoom();
                      setState(() {});
                    },
                    onToggleKeyboard: _toggleKeyboard,
                    onHelp: _showGestureHelp,
                    onQuality: _showQuality,
                    onLeftClick: () => _touch.click(),
                    onRightClick: () => _touch.click(right: true),
                    onToggleDrag: _touch.toggleDrag,
                    dragArmed: _touch.dragArmed || _touch.leftButtonHeld,
                    onControlKey: _sendControlKey,
                    onSendClipboard: () async => _clipboard?.syncNow(),
                    onToggleStats: _toggleStats,
                    onUpload: _pickAndUpload,
                    onFolder: _sendFolder,
                    onSendPng: _png ? () => _imageAction(send: true) : null,
                    onCopyPng: _png && _pendingImage != null ? () => _imageAction(send: false) : null,
                    onDownload: _startDownload,
                    onTransfers: () {
                      final manager = _fileTransfer;
                      if (manager != null) _showTransferProgress(manager);
                    },
                    onDisconnect: () async {
                      _cancelAllInput();
                      await _session.disconnect();
                      if (context.mounted) Navigator.of(context).pop();
                    },
                  ),
                ),
              if (_keyboardVisible) _buildKeyboard(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildKeyboard() => RemoteKeyboard(
        controller: _textInputCtrl,
        focusNode: _textFocus,
        onKey: _onKey,
        onFocusLost: _cancelAllInput,
        onDismiss: _toggleKeyboard,
        onControlKey: _sendControlKey,
      );

  /// 自定义视频层：按视频宽高比 letterbox，Texture 强制铺满计算出的区域。
  Widget _buildRemoteVideo() {
    return ColoredBox(
      color: Colors.black,
      child: ListenableBuilder(
        listenable: _renderer,
        builder: (context, _) {
          final textureId = _renderer.textureId;
          if (textureId == null || !_renderer.renderVideo) {
            return const SizedBox.expand();
          }

          final vw = _renderer.videoWidth.toDouble();
          final vh = _renderer.videoHeight.toDouble();
          final aspect =
              (vw > 0 && vh > 0) ? vw / vh : _renderer.value.aspectRatio;

          return LayoutBuilder(
            builder: (context, constraints) {
              final maxW = constraints.maxWidth;
              final maxH = constraints.maxHeight;
              if (!maxW.isFinite || !maxH.isFinite || maxW <= 0 || maxH <= 0) {
                return SizedBox.expand(child: Texture(textureId: textureId));
              }

              // contain：完整显示远程画面，必要时留黑边；
              // 与触控坐标映射共用 fitContain，保证光标与画面对齐
              final rect = fitContain(
                contentW: aspect,
                contentH: 1,
                boxW: maxW,
                boxH: maxH,
              );

              return Center(
                child: SizedBox(
                  width: rect.width,
                  height: rect.height,
                  child: Texture(
                    textureId: textureId,
                    filterQuality: FilterQuality.low,
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildVirtualCursor(BuildContext context) {
    return Positioned.fill(
      child: LayoutBuilder(
        builder: (context, constraints) {
          _touch.setViewportSize(constraints.maxWidth, constraints.maxHeight);
          final screen = _touch.cursorScreenPosition();
          if (screen == null) return const SizedBox.shrink();

          return Stack(
            children: [
              Positioned(
                left: screen.dx - 3,
                top: screen.dy - 1,
                child: const IgnorePointer(
                  child: CustomPaint(
                    size: Size(20, 20),
                    painter: CursorPainter(),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  void dispose() {
    unawaited(widget.connectionLog?.finish());
    _capabilityTimer?.cancel();
    _firstFrameTimeout?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _touch.onCursorMoved = null;
    _touch.onTransformChanged = null;
    _cancelAllInput();
    _textRelay.dispose();
    for (final s in _subs) {
      s.cancel();
    }
    _fileTransfer?.dispose();
    _clipboard?.dispose();
    _stats?.stop();
    WakelockPlus.disable();
    if (!_fileOnly) _restoreOrientation();
    _touch.dispose();
    _session.dispose();
    _generation++;
    if (_rendererReady) _renderer.dispose();
    _textInputCtrl.dispose();
    _textFocus.dispose();
    super.dispose();
  }
}
