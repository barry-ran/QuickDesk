import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/app_strings.dart';
import '../protocol/signaling/lan.dart';
import '../protocol/signaling/lan_pair.dart';
import 'access_controls.dart';

Future<bool> reviewLan(BuildContext context, LanReview prompt,
    {required bool host}) async {
  final route = DialogRoute<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => LanCheckDialog(prompt: prompt, host: host));
  final navigator = Navigator.of(context, rootNavigator: true);
  unawaited(prompt.ended.then((_) {
    if (navigator.mounted && route.isActive) navigator.removeRoute(route);
  }));
  return await navigator.push<bool>(route) ?? false;
}

class LanCheckDialog extends StatefulWidget {
  final LanReview prompt;
  final bool host;
  const LanCheckDialog({super.key, required this.prompt, required this.host});
  @override
  State<LanCheckDialog> createState() => _LanCheckState();
}

class _LanCheckState extends State<LanCheckDialog> {
  bool _checked = false;
  Timer? _timer;
  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final prompt = widget.prompt;
    final remaining =
        (prompt.deadline.difference(DateTime.now()).inSeconds + 1).clamp(0, 90);
    final theme = Theme.of(context);
    return AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.all(16),
        titlePadding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
        contentPadding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
        actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        title:
            ReviewHeading(title: L10n.t('access.lanCheck'), seconds: remaining),
        content: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(L10n.t(widget.host ? 'access.lanFrom' : 'access.lanTo',
                  {'ip': prompt.peer})),
              const SizedBox(height: 8),
              Text(
                  '${roleLabel(prompt.role)} · ${prompt.days == 0 ? L10n.t("access.once") : L10n.t("access.days", {
                          "n": prompt.days
                        })}',
                  style: theme.textTheme.titleMedium),
              const SizedBox(height: 16),
              DecoratedBox(
                  decoration: BoxDecoration(
                      color: theme.colorScheme.primaryContainer,
                      borderRadius: BorderRadius.circular(12)),
                  child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                              '${prompt.sas.substring(0, 5)} ${prompt.sas.substring(5)}',
                              style: theme.textTheme.headlineMedium?.copyWith(
                                  fontFeatures: const [
                                    FontFeature.tabularFigures()
                                  ],
                                  fontWeight: FontWeight.bold,
                                  color:
                                      theme.colorScheme.onPrimaryContainer))))),
              const SizedBox(height: 16),
              Text(L10n.t('access.lanCompare')),
              CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _checked,
                  onChanged: (v) => setState(() => _checked = v == true),
                  title: Text(L10n.t('access.lanChecked'))),
            ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(L10n.t('access.decline'))),
          FilledButton(
              onPressed: !_checked || remaining == 0
                  ? null
                  : () => Navigator.pop(context, true),
              child: Text(L10n.t(
                  widget.host && prompt.days > 0
                      ? 'access.allowTrust'
                      : 'access.lanAccept',
                  {'n': prompt.days}))),
        ]);
  }
}

class LocalTrustPage extends StatefulWidget {
  final Future<void> Function(String id)? onRevoke;
  const LocalTrustPage({super.key, this.onRevoke});
  @override
  State<LocalTrustPage> createState() => _TrustState();
}

class _TrustState extends State<LocalTrustPage> {
  bool get _host => widget.onRevoke != null;
  late final _vault = LocalTrustStore(host: _host);
  bool _busy = false;
  List<LocalTrust> _records = [];
  String? _message;
  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh([LocalTrust? target]) async {
    if (_busy) return;
    if (target != null) {
      final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
                  title: Text(L10n.t('access.lanRevoke')),
                  content: Text(
                      '${_host ? target.peer : target.endpoint} · ${roleLabel(target.role)}\n\n${L10n.t(_host ? "access.lanHostRevokeHint" : "access.lanRevokeHint")}'),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: Text(L10n.t('common.cancel'))),
                    FilledButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: Text(L10n.t('invite.revoke'))),
                  ]));
      if (!mounted || confirmed != true) return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      if (target != null) {
        bool confirmed = true;
        if (_host) {
          await widget.onRevoke!(target.id);
        } else {
          final endpoint = LanEndpoint.parse(target.endpoint);
          if (endpoint == null) {
            await _vault.remove(target.id);
            confirmed = false;
          } else {
            confirmed = await endpoint.forget(target, vault: _vault);
          }
        }
        _message =
            L10n.t(confirmed ? 'access.lanRevoked' : 'access.lanOffline');
      }
      _records = await _vault.all();
    } catch (_) {
      _message = L10n.t('access.storage');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _when(int value) => value == 0
      ? '–'
      : shortDate(DateTime.fromMillisecondsSinceEpoch(value * 1000));
  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: Text(L10n.t('access.lanTrusted')), actions: [
        IconButton(
            onPressed: _busy ? null : () => _refresh(),
            icon: const Icon(Icons.refresh)),
      ]),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        if (_busy) const LinearProgressIndicator(),
        if (_message != null) Text(_message!),
        if (!_busy && _records.isEmpty)
          Padding(
              padding: const EdgeInsets.symmetric(vertical: 28),
              child: Text(L10n.t('access.lanEmpty'))),
        for (final row in _records)
          Card(
              child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                            '${_host ? row.peer : row.endpoint} · ${roleLabel(row.role)}',
                            style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: 8),
                        Text(
                            '${row.device} · ${row.id.substring(0, 8).toUpperCase()}'),
                        Text(L10n.t(
                            'access.created', {'date': _when(row.created)})),
                        Text(L10n.t(
                            'access.lastUsed', {'date': _when(row.used)})),
                        Text(L10n.t(
                            'access.until', {'date': _when(row.expires)})),
                        Align(
                            alignment: Alignment.centerRight,
                            child: TextButton(
                                onPressed: _busy ? null : () => _refresh(row),
                                child: Text(L10n.t('invite.revoke')))),
                      ]))),
      ]));
}
