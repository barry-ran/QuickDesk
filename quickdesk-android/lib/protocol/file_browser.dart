// Session-scoped capabilities from remoting/proto/file_transfer.proto.
part of 'file_transfer.dart';

class RemoteEntry {
  final String _id;
  final String name;
  final bool folder;
  final int size;
  const RemoteEntry._(this._id, this.name, this.folder, this.size);
}

class RemoteDirectory {
  final String _id;
  final String _parent;
  final String name;
  final List<RemoteEntry> entries;
  final bool truncated;
  bool get isRoot => _id.isEmpty;

  RemoteDirectory._(
      this._id, this._parent, this.name, List<RemoteEntry> rows, this.truncated)
      : entries = List.unmodifiable(rows);
}

/// A new listing invalidates the host's previous entry IDs, even on refresh.
/// Keep the listing pipe open until all selected-file channels finish.
class RemoteFileBrowser {
  RemoteFileBrowser._(this._owner, this.folders);
  final FileTransferManager _owner;
  final bool folders;
  FileTransferChannel? _pipe;
  Timer? _deadline;
  int _request = 0;
  String _requested = '';
  bool _sent = false;
  _Listing? _pending;
  RemoteDirectory? _directory;
  bool _failed = false;
  bool get failed => _failed;
  bool get loading => _pending != null;
  RemoteDirectory? get directory => _directory;
  bool get busy =>
      _owner._tasks.any((task) => !task.finished && task._browserId != null);

  void roots() => _requestListing('');

  void parent() {
    final current = directory;
    if (current != null && !current.isRoot) _requestListing(current._parent);
  }

  void refresh() => _requestListing(directory?._id ?? '');

  void open(RemoteEntry entry) {
    if (entry.folder && directory?.entries.contains(entry) == true) {
      _requestListing(entry._id);
    }
  }

  void _requestListing(String id) {
    if (_owner._disposed || busy || loading) return;
    _directory = null;
    _pending = _Listing();
    _requested = id;
    _sent = false;
    _failed = false;
    _request++;
    _deadline = Timer(const Duration(seconds: 10), _fail);
    _owner._changed();
    if (_pipe != null) {
      _send();
    } else {
      unawaited(_create(_request));
    }
  }

  Future<void> _create(int request) async {
    try {
      final pipe = await _owner._createChannel('quickdesk-file-browser');
      if (_owner._disposed || request != _request || !loading) {
        await pipe.close();
        return;
      }
      _pipe = pipe;
      pipe.onOpen = _send;
      pipe.onClosed = () {
        if (_pipe == pipe) _fail();
      };
      pipe.onData = (data) {
        if (_pipe != pipe || !_sent || !loading) return;
        try {
          final result = _pending!.read(data, _request, _requested.isEmpty);
          if (result == null) return;
          _deadline?.cancel();
          _directory = result;
          _pending = null;
          _owner._changed();
        } catch (_) {
          _fail();
        }
      };
      if (pipe.isOpen) _send();
    } catch (_) {
      if (request == _request && loading) _fail();
    }
  }

  Future<void> _send() async {
    final pipe = _pipe;
    if (pipe == null || !pipe.isOpen || !loading || _sent) return;
    final request = _request;
    _sent = true;
    try {
      await pipe.send(concatBytes([
        varintField(1, request),
        if (_requested.isNotEmpty) lengthDelimitedField(2, _requested),
      ]));
    } catch (_) {
      if (pipe == _pipe && request == _request) _fail();
    }
  }

  bool canDownload(RemoteEntry entry) {
    final current = directory;
    return current != null &&
        !current.isRoot &&
        current.entries.contains(entry) &&
        (!entry.folder || folders);
  }

  void download(Iterable<RemoteEntry> entries, String localDirectory) {
    final selected = entries.toSet();
    if (_owner._disposed ||
        busy ||
        selected.isEmpty ||
        selected.length + _owner._tasks.where((t) => !t.finished).length >
            256 ||
        !selected.every(canDownload)) {
      throw StateError('Selection is unavailable');
    }
    for (final entry in selected) {
      _owner._enqueue(
          entry.folder ? '${entry.name}.zip' : entry.name, localDirectory, true,
          browserId: entry.folder ? 'qd-folder:${entry._id}' : entry._id);
    }
  }

  void _fail() {
    _close();
    if (_owner._disposed) return;
    _failed = true;
    for (final task in _owner.tasks) {
      if (task._browserId != null && !task.finished) _owner.cancel(task.id);
    }
    _owner._changed();
  }

  void _close() {
    _deadline?.cancel();
    _directory = null;
    _pending = null;
    final pipe = _pipe;
    _pipe = null;
    if (pipe != null) {
      pipe.onOpen = null;
      pipe.onData = null;
      pipe.onClosed = null;
      unawaited(pipe.close().catchError((_) {}));
    }
  }
}

class _Listing {
  final _rows = <RemoteEntry>[];
  final _ids = <String>{};
  (String, String, String)? _header;
  bool _truncated = false;
  static final _id = RegExp(r'^[a-fA-F0-9]{32}$');

  String _text(ProtobufReader reader, {bool token = false}) {
    final bytes = reader.readBytes();
    if (bytes.length > 1024) throw const FormatException();
    final value = utf8.decode(bytes);
    if (token &&
        value.isNotEmpty &&
        (!_id.hasMatch(value) || value == '00000000000000000000000000000000')) {
      throw const FormatException();
    }
    return value;
  }

  void _skip(ProtobufReader reader, int wireType) {
    final before = reader.offset;
    reader.skipField(wireType);
    if (reader.offset <= before || reader.offset > reader.data.length) {
      throw const FormatException();
    }
  }

  RemoteEntry _entry(Uint8List bytes) {
    final r = ProtobufReader(bytes);
    var id = '', name = '';
    var folder = false;
    var size = 0;
    while (r.hasMore) {
      final tag = r.readTag();
      switch ((tag.fieldNumber, tag.wireType)) {
        case (1, 2):
          id = _text(r, token: true);
        case (2, 2):
          name = _text(r);
        case (3, 0):
          folder = r.readVarint() != 0;
        case (4, 0):
          size = r.readVarint();
        default:
          _skip(r, tag.wireType);
      }
    }
    if (id.isEmpty || name.isEmpty || size < 0 || !_ids.add(id)) {
      throw const FormatException();
    }
    return RemoteEntry._(id, name, folder, size);
  }

  RemoteDirectory? read(Uint8List data, int request, bool root) {
    if (data.isEmpty || data.length > 8192) throw const FormatException();
    final r = ProtobufReader(data);
    var id = '', parent = '', name = '';
    var seq = 0;
    var last = false, truncated = false, error = false;
    final rows = <Uint8List>[];
    while (r.hasMore) {
      final tag = r.readTag();
      switch ((tag.fieldNumber, tag.wireType)) {
        case (1, 0):
          seq = r.readVarint();
        case (2, 2):
          id = _text(r, token: true);
        case (3, 2):
          name = _text(r);
        case (4, 2):
          parent = _text(r, token: true);
        case (5, 2):
          rows.add(r.readBytes());
        case (6, 0):
          last = r.readVarint() != 0;
        case (7, 0):
          truncated = r.readVarint() != 0;
        case (8, 0):
          r.readVarint();
          error = true;
        default:
          _skip(r, tag.wireType);
      }
    }
    if (seq <= 0) throw const FormatException();
    if (seq != request) return null;
    if (error ||
        root != id.isEmpty ||
        _rows.length + rows.length > 1024 ||
        (!last && rows.isEmpty)) {
      throw const FormatException();
    }
    _header ??= (id, parent, name);
    if (_header != (id, parent, name)) throw const FormatException();
    for (final bytes in rows) {
      final entry = _entry(bytes);
      if (root && !entry.folder) throw const FormatException();
      _rows.add(entry);
    }
    _truncated |= truncated;
    return last ? RemoteDirectory._(id, parent, name, _rows, _truncated) : null;
  }
}
