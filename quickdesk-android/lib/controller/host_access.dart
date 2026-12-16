import 'dart:async';

import 'package:flutter/material.dart';

import '../account/account_service.dart';
import '../api/device_access.dart';
import '../api/signaling_api.dart';
import '../l10n/app_strings.dart';
import '../protocol/session_access.dart';
import 'access_controls.dart';

Future<bool> _confirm(
        BuildContext context, String title, String message) async =>
    await showDialog<bool>(
        context: context,
        builder: (ctx) =>
            AlertDialog(title: Text(title), content: Text(message), actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(L10n.t('common.cancel'))),
              FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(L10n.t('access.confirm'))),
            ])) ??
    false;

String _role(Payload row) =>
    roleLabel(SessionRole.values.byName(row['role'] as String));
String _date(Object? raw) {
  final date = DateTime.tryParse('$raw');
  return date == null ? '–' : shortDate(date);
}

class TrustedPage extends StatefulWidget {
  final DeviceAccess access;
  final String? secret;
  final AccountService? account;
  const TrustedPage(
      {super.key, required this.access, this.secret, this.account})
      : assert((secret == null) != (account == null));
  @override
  State<TrustedPage> createState() => _TrustedPageState();
}

class _TrustedPageState extends State<TrustedPage> {
  int? _epoch;
  bool _busy = false;
  String? _error;
  List<Payload> _rows = [];
  bool get _current =>
      mounted &&
      (widget.account == null ||
          widget.account!.isLoggedIn && widget.account!.sessionEpoch == _epoch);
  @override
  void initState() {
    super.initState();
    _epoch = widget.account?.sessionEpoch;
    widget.account?.addListener(_accountChange);
    _load();
  }

  void _accountChange() {
    if (!_current && mounted) {
      setState(() => _rows = []);
      Navigator.of(context).maybePop();
    }
  }

  @override
  void dispose() {
    widget.account?.removeListener(_accountChange);
    super.dispose();
  }

  Future<void> _load([Payload? revoke]) async {
    if (_busy || !_current) return;
    if (revoke != null &&
        !await _confirm(
            context,
            L10n.t('access.revokeConfirm', {'name': revoke['name']}),
            L10n.t('access.trustHint'))) {
      return;
    }
    if (!_current) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final rows = await widget.access.trusted(
          account: widget.account,
          secret: widget.secret,
          revoke: revoke?['id'] as String?);
      if (!_current) return;
      _rows = rows
          .where((r) =>
              r['id'] is String &&
              const ['view', 'file', 'control'].contains(r['role']))
          .toList();
    } catch (e) {
      if (_current) _error = accessError(e);
    } finally {
      if (_current) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: Text(L10n.t('access.trustList')), actions: [
        IconButton(
            onPressed: _busy ? null : () => _load(),
            icon: const Icon(Icons.refresh)),
      ]),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text(L10n.t('access.trustHint')),
        if (_busy) const LinearProgressIndicator(),
        if (_error != null)
          Text(_error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error)),
        if (_rows.isEmpty && !_busy && _error == null)
          Padding(
              padding: const EdgeInsets.symmetric(vertical: 28),
              child: Text(L10n.t('access.emptyTrusted'))),
        for (final row in _rows)
          Card(
              child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${row['name']} · ${_role(row)}',
                            style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: 8),
                        Text(L10n.t('access.created',
                            {'date': _date(row['created_at'])})),
                        Text(L10n.t('access.lastUsed',
                            {'date': _date(row['last_used_at'])})),
                        Text(L10n.t('access.until',
                            {'date': _date(row['expires_at'])})),
                        Align(
                            alignment: Alignment.centerRight,
                            child: TextButton(
                                onPressed: _busy ? null : () => _load(row),
                                child: Text(L10n.t('invite.revoke')))),
                      ]))),
      ]));
}

class HostAccessPanel extends StatefulWidget {
  final DeviceAccess access;
  final String secret;
  final bool online;
  final ValueChanged<bool> onCodeEnabled;
  const HostAccessPanel(
      {super.key,
      required this.access,
      required this.secret,
      required this.online,
      required this.onCodeEnabled});
  @override
  State<HostAccessPanel> createState() => _HostAccessState();
}

class _HostAccessState extends State<HostAccessPanel>
    with WidgetsBindingObserver {
  Timer? _refresh;
  AccessPolicy? _policy;
  bool _busy = false,
      _reviewing = false,
      _polling = false,
      _resumed = true,
      _legacy = false;
  int _epoch = 0;
  String? _error, _alerted;
  Payload? _pending;
  bool get _canPoll => widget.online && _policy?.requests == true && _resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.online) _update();
  }

  @override
  void didUpdateWidget(HostAccessPanel old) {
    super.didUpdateWidget(old);
    if (widget.online != old.online || widget.secret != old.secret) {
      _epoch++;
      _pending = null;
      _busy = false;
      _refresh?.cancel();
      if (widget.online) _update();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _resumed = state == AppLifecycleState.resumed;
    if (_resumed) _poll();
  }

  @override
  void dispose() {
    _refresh?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _update({String? password, bool? code, bool? requests}) async {
    if (_busy) return;
    final epoch = ++_epoch;
    _refresh?.cancel();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final next = await widget.access.policy(widget.secret,
          password: password, code: code, requests: requests);
      if (!mounted || epoch != _epoch) return;
      _legacy = false;
      _policy = next;
      widget.onCodeEnabled(next.code);
      if (!next.requests) _pending = null;
    } catch (e) {
      if (!mounted || epoch != _epoch) return;
      _legacy = e is SignalingApiException &&
          const [404, 405, 501].contains(e.statusCode);
      _error = _legacy ? L10n.t('access.legacy') : accessError(e);
    } finally {
      if (mounted && epoch == _epoch) {
        setState(() => _busy = false);
        if (widget.online && !_legacy && widget.access.secure) {
          if (_policy == null) {
            _refresh = Timer(const Duration(seconds: 15), () => _update());
          } else if (_policy!.requests) {
            _refresh =
                Timer.periodic(const Duration(seconds: 3), (_) => _poll());
            _poll();
          }
        }
      }
    }
  }

  Future<void> _poll() async {
    if (!_canPoll || _polling || _busy || _reviewing || !mounted) return;
    _polling = true;
    final epoch = _epoch;
    try {
      final rows = await widget.access.incoming(widget.secret);
      if (!mounted || epoch != _epoch || !_canPoll || _reviewing) return;
      final row = rows.firstOrNull;
      if (row?['id'] != _pending?['id'] ||
          _error == L10n.t('access.requestError')) {
        setState(() {
          _pending = row;
          if (_error == L10n.t('access.requestError')) _error = null;
        });
      }
      if (row != null &&
          _alerted != row['id'] &&
          ModalRoute.of(context)?.isCurrent == true) {
        _alerted = row['id'] as String;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(L10n.t('access.requestTitle')),
            action: SnackBarAction(
                label: L10n.t('access.review'),
                onPressed: () {
                  if (mounted && identical(_pending, row)) _review(row);
                })));
      }
    } catch (_) {
      if (mounted && epoch == _epoch && _canPoll) {
        setState(() => _error = L10n.t('access.requestError'));
      }
    } finally {
      _polling = false;
    }
  }

  Future<void> _review(Payload request) async {
    if (_reviewing || !_canPoll || _busy || !identical(request, _pending)) {
      return;
    }
    _reviewing = true;
    final epoch = _epoch;
    try {
      final expires = DateTime.parse(request['expires_at'] as String);
      if (!expires.isAfter(DateTime.now())) {
        setState(() => _pending = null);
        return;
      }
      final decision = await showDialog<int>(
          context: context, builder: (_) => ApprovalDialog(row: request));
      if (!mounted ||
          epoch != _epoch ||
          !_canPoll ||
          decision == null ||
          !identical(request, _pending)) {
        return;
      }
      if (!expires.isAfter(DateTime.now())) {
        setState(() => _pending = null);
        return;
      }
      await widget.access.decide(widget.secret, request,
          allow: decision >= 0, days: decision < 0 ? 0 : decision);
      if (!mounted || epoch != _epoch) return;
      setState(() {
        _pending = null;
        _error = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              L10n.t(decision >= 0 ? 'access.allowed' : 'access.rejected'))));
    } catch (_) {
      if (mounted && epoch == _epoch) {
        setState(() => _error = L10n.t('access.approveError'));
      }
    } finally {
      _reviewing = false;
    }
  }

  Future<void> _password() async {
    final value = await showDialog<String>(
        context: context, builder: (_) => const _PasswordDialog());
    if (mounted && value != null) await _update(password: value);
  }

  @override
  Widget build(BuildContext context) {
    final policy = _policy;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (_pending != null && _canPoll)
        Card(
            color: Theme.of(context).colorScheme.secondaryContainer,
            child: ListTile(
                leading: const Icon(Icons.person_add_alt_outlined),
                title: Text(L10n.t('access.requestTitle')),
                subtitle: Text('${_pending!['name']} · ${_role(_pending!)}'),
                trailing: TextButton(
                    onPressed: () => _review(_pending!),
                    child: Text(L10n.t('access.review'))))),
      if (_error != null && widget.online && !_legacy)
        Text(_error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error)),
      Card(
          child: ExpansionTile(
              title: Text(L10n.t('access.security')),
              leading: const Icon(Icons.shield_outlined),
              onExpansionChanged: (expanded) {
                if (expanded && !_busy) _update();
              },
              childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              children: [
            if (_busy) const LinearProgressIndicator(),
            if (_error != null && (!widget.online || _legacy)) Text(_error!),
            if (_error != null && !_legacy)
              TextButton(
                  onPressed: _busy ? null : () => _update(),
                  child: Text(L10n.t('access.retry'))),
            if (policy != null && !_legacy) ...[
              SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: Text(L10n.t('access.accessCode')),
                  subtitle: Text(L10n.t('access.policyHint')),
                  value: policy.code,
                  onChanged: _busy
                      ? null
                      : (value) async {
                          if (!value &&
                              !await _confirm(
                                  context,
                                  L10n.t('access.disableCode'),
                                  L10n.t('access.disableWarn'))) {
                            return;
                          }
                          if (mounted) await _update(code: value);
                        }),
              const Divider(),
              ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(L10n.t('access.password')),
                  subtitle: Text(L10n.t(
                      policy.password ? 'access.configured' : 'access.notSet')),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: _busy ? null : _password),
              if (policy.password)
                TextButton(
                    onPressed: _busy
                        ? null
                        : () async {
                            if (await _confirm(
                                    context,
                                    L10n.t('access.clearPassword'),
                                    L10n.t('access.passwordWarn')) &&
                                mounted) {
                              await _update(password: '');
                            }
                          },
                    child: Text(L10n.t('access.clearPassword'))),
              const Divider(),
              SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: policy.requests,
                  title: Text(L10n.t('access.allowRequests')),
                  subtitle: Text(L10n.t('access.requestPolicy')),
                  onChanged: _busy ? null : (v) => _update(requests: v)),
              ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.verified_user_outlined),
                  title: Text(L10n.t('access.trustList')),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => TrustedPage(
                              access: widget.access, secret: widget.secret)))),
            ],
          ])),
    ]);
  }
}

class ApprovalDialog extends StatefulWidget {
  final Payload row;
  const ApprovalDialog({super.key, required this.row});
  @override
  State<ApprovalDialog> createState() => _ApprovalState();
}

class _ApprovalState extends State<ApprovalDialog> {
  int _days = 0;
  Timer? _timer;
  late final DateTime _expires =
      DateTime.parse(widget.row['expires_at'] as String);
  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (!_expires.isAfter(DateTime.now()) &&
          ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop();
        return;
      }
      setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    final requested = row['trust_days'] as int;
    final file = row['role'] == 'file';
    final remaining =
        (_expires.difference(DateTime.now()).inSeconds + 1).clamp(0, 60);
    return AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.all(16),
        titlePadding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
        contentPadding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
        actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        title: ReviewHeading(
            title: L10n.t('access.requestTitle'), seconds: remaining),
        content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${row['name']}',
                  style: Theme.of(context).textTheme.titleMedium),
              Text('${row['ip']}'),
              const SizedBox(height: 12),
              Text(L10n.t('access.requestMeta', {'role': _role(row)}),
                  style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              Text(L10n.t(file ? 'access.hostFiles' : 'access.reviewHint')),
              if (!file && requested > 0) ...[
                const SizedBox(height: 12),
                Text(L10n.t('access.trustRequested', {'n': requested})),
                const SizedBox(height: 8),
                TrustDuration(
                    days: _days,
                    maximum: requested,
                    onChanged: (v) => setState(() => _days = v!)),
              ],
            ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, -1),
              child: Text(L10n.t('access.decline'))),
          if (!file)
            FilledButton(
                onPressed:
                    remaining == 0 ? null : () => Navigator.pop(context, _days),
                child: Text(_days == 0
                    ? L10n.t('access.allow')
                    : L10n.t('access.allowTrust', {'n': _days}))),
        ]);
  }
}

class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog();
  @override
  State<_PasswordDialog> createState() => _PasswordState();
}

class _PasswordState extends State<_PasswordDialog> {
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  String? _error;
  @override
  void dispose() {
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
          scrollable: true,
          title: Text(L10n.t('access.setPassword')),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(L10n.t('access.passwordHint')),
            for (final controller in [_password, _confirm])
              Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: TextField(
                      controller: controller,
                      obscureText: true,
                      autocorrect: false,
                      enableSuggestions: false,
                      keyboardType: TextInputType.visiblePassword,
                      decoration: InputDecoration(
                          labelText: L10n.t(controller == _password
                              ? 'access.password'
                              : 'access.confirmPassword')))),
            if (_error != null)
              Text(_error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ]),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(L10n.t('common.cancel'))),
            FilledButton(
                onPressed: () {
                  if (!validPassword(_password.text)) {
                    setState(() => _error = L10n.t('access.passwordHint'));
                    return;
                  }
                  if (_password.text != _confirm.text) {
                    setState(() => _error = L10n.t('access.mismatch'));
                    return;
                  }
                  Navigator.pop(context, _password.text);
                },
                child: Text(L10n.t('account.save'))),
          ]);
}
