import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_strings.dart';
import '../protocol/session_access.dart';
import 'account_service.dart';

class InvitationPage extends StatefulWidget {
  final AccountService account;
  final String device;
  final bool supportsFiles;
  const InvitationPage({super.key, required this.account, required this.device, this.supportsFiles = true});

  @override
  State<InvitationPage> createState() => _InvitationPageState();
}

class _InvitationPageState extends State<InvitationPage> {
  late final int _epoch;
  SessionRole _role = SessionRole.view;
  int _seconds = 300;
  int _uses = 1;
  bool _busy = false;
  bool _unsupported = false;
  String? _message;
  Map<String, dynamic>? _created;
  List<Map<String, dynamic>> _rows = [];

  String get _path => '/v1/me/devices/${Uri.encodeComponent(widget.device)}/invitations';
  bool get _current => mounted && widget.account.isLoggedIn &&
      widget.account.sessionEpoch == _epoch;

  @override
  void initState() {
    super.initState();
    _epoch = widget.account.sessionEpoch;
    widget.account.addListener(_accountChanged);
    _run();
  }

  void _accountChanged() {
    if (!_current && mounted) {
      _created = null;
      _rows = [];
      Navigator.of(context).pop();
    }
  }

  Future<void> _run({bool create = false, String? revoke}) async {
    if (_busy || !_current) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      if (create) {
        final result = await widget.account.request('POST', _path, body: {
          'role': _role.name, 'expires_in': _seconds, 'max_uses': _uses,
        });
        if (!_current) return;
        if (result['code'] is! String || result['role'] != _role.name) {
          throw const FormatException();
        }
        _created = result;
      } else if (revoke != null) {
        await widget.account.request('DELETE', '$_path/${Uri.encodeComponent(revoke)}');
        if (!_current) return;
        if (_created?['id'] == revoke) _created = null;
        _rows.removeWhere((row) => row['id'] == revoke);
      }
      final data = await widget.account.request('GET', _path);
      if (!_current) return;
      final rows = (data['items'] as List).whereType<Map<String, dynamic>>().toList();
      _rows = rows.where((row) => row['id'] is String).toList();
      if (_created != null && !_rows.any((row) => row['id'] == _created!['id'])) {
        _created = null;
      }
    } catch (e) {
      if (!_current) return;
      _unsupported = e is AccountException && [404, 405, 501].contains(e.statusCode);
      _message = L10n.t(_unsupported ? 'invite.unsupported' : 'invite.error');
    } finally {
      if (_current) setState(() => _busy = false);
    }
  }

  Future<void> _copy() async {
    if (!_current || _created == null) return;
    try {
      await Clipboard.setData(ClipboardData(text: _created!['code'] as String));
      if (_current) setState(() => _message = L10n.t('invite.copied'));
    } catch (_) {
      if (_current) setState(() => _message = L10n.t('invite.error'));
    }
  }

  String _label(String role) => L10n.t(switch (role) {
    'control' => 'connect.connect',
    'file' => 'file.transfer',
    _ => 'remote.view',
  });

  @override
  Widget build(BuildContext context) {
    final canEdit = !_busy && !_unsupported;
    return Scaffold(
      appBar: AppBar(title: Text(L10n.t('invite.title')), actions: [
        IconButton(onPressed: _busy ? null : () => _run(), icon: const Icon(Icons.refresh)),
      ]),
      body: SafeArea(child: ListView(padding: const EdgeInsets.all(20), children: [
        SelectableText(widget.device, style: Theme.of(context).textTheme.titleLarge),
        Text(L10n.t('invite.hint')),
        const SizedBox(height: 12),
        DropdownButtonFormField<SessionRole>(
          initialValue: _role, decoration: InputDecoration(labelText: L10n.t('invite.scope')),
          items: [for (final role in [SessionRole.view, if (widget.supportsFiles) SessionRole.file, SessionRole.control])
            DropdownMenuItem(value: role, child: Text(_label(role.name)))],
          onChanged: canEdit ? (v) => setState(() => _role = v!) : null,
        ),
        DropdownButtonFormField<int>(
          initialValue: _seconds, decoration: InputDecoration(labelText: L10n.t('invite.valid')),
          items: [for (final s in [300, 1800, 3600, 86400])
            DropdownMenuItem(value: s, child: Text(L10n.t('invite.minutes', {'n': s ~/ 60})))],
          onChanged: canEdit ? (v) => setState(() => _seconds = v!) : null,
        ),
        DropdownButtonFormField<int>(
          initialValue: _uses, decoration: InputDecoration(labelText: L10n.t('invite.uses')),
          items: [for (var i = 1; i <= 20; i++) DropdownMenuItem(value: i, child: Text('$i'))],
          onChanged: canEdit ? (v) => setState(() => _uses = v!) : null,
        ),
        const SizedBox(height: 12),
        FilledButton(onPressed: canEdit ? () => _run(create: true) : null,
            child: Text(L10n.t('invite.create'))),
        if (_busy) const LinearProgressIndicator(),
        if (_message != null) Text(_message!),
        if (_created != null) ...[
          SelectableText(_created!['code'] as String),
          OutlinedButton(onPressed: _busy ? null : _copy, child: Text(L10n.t('invite.copy'))),
        ],
        for (final row in _rows)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('${_label(row["role"].toString())} · ${row["remaining"]}/${row["max_uses"]}'),
            subtitle: Text(DateTime.tryParse(row['expires_at'].toString())?.toLocal().toString().split('.').first ?? '—'),
            trailing: TextButton(onPressed: _busy ? null : () => _run(revoke: row['id'] as String),
                child: Text(L10n.t('invite.revoke'))),
          ),
      ])),
    );
  }

  @override
  void dispose() {
    widget.account.removeListener(_accountChanged);
    _created = null;
    super.dispose();
  }
}
