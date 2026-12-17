/// connect_page.dart - 连接页：输入设备 ID + 访问码发起连接
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../api/signaling_api.dart';
import '../api/device_access.dart';
import '../protocol/signaling/lan.dart';
import 'access_controls.dart';
import 'local_access.dart';
import '../protocol/signaling/lan_pair.dart';
import '../account/account_scope.dart';
import '../account/connection_log.dart';
import '../core/app_settings.dart';
import '../protocol/session_access.dart';
import '../l10n/app_strings.dart';
import 'connection_store.dart';
import 'remote/remote_page.dart';

class ConnectPage extends StatefulWidget {
  const ConnectPage({super.key, this.accessFactory});
  final DeviceAccess Function(AppSettings, String)? accessFactory;

  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

enum _Method {
  owner,
  trust,
  code,
  invite,
  password,
  request,
  lan,
  lanTrustMethod
}

class _ConnectPageState extends State<ConnectPage> {
  final _deviceIdCtrl = TextEditingController();
  final _accessCodeCtrl = TextEditingController();
  final _serverCtrl = TextEditingController();
  final _apiKeyCtrl = TextEditingController();
  final _scroll = ScrollController();
  final _store = ConnectionStore();
  List<ConnectionEntry> _entries = [];
  String? _error;
  AppSettings? _settings;
  bool _relayOnly = false;
  bool _connecting = false, _reveal = false;
  String _stage = 'connect.verifying';
  SessionRole _role = SessionRole.control;
  _Method? _method;
  DeviceAccess? _access;
  AccessCapabilities? _caps;
  DeviceTrust? _trust;
  PendingRequest? _pending;
  Timer? _timer;
  int _epoch = 0, _days = 0;
  LanEndpoint? _local;
  List<LocalTrust> _localRecords = [];
  LocalTrust? get _localTrust => _localRecords
      .where((r) => r.role == _role && r.valid && r.endpoint == _local?.address)
      .lastOrNull;

  Future<void> _loadLocal() async {
    final epoch = _epoch;
    try {
      final rows = await const LocalTrustStore(host: false).all();
      if (_current(epoch)) {
        setState(() {
          _localRecords = rows;
          if (_method == _Method.lanTrustMethod && _localTrust == null) {
            _select(_Method.lan);
          }
        });
      }
    } catch (_) {
      if (_current(epoch)) setState(() => _localRecords = []);
    }
  }

  Future<bool> _reviewLan(LanReview request) async {
    if (!mounted ||
        !_connecting ||
        _local == null ||
        ModalRoute.of(context)?.isCurrent != true) {
      return false;
    }
    final accepted = await reviewLan(context, request, host: false);
    if (mounted && accepted) setState(() => _stage = 'access.lanAwait');
    return mounted && accepted;
  }

  String get _target => _deviceIdCtrl.text.trim();
  String get _id => _target.replaceAll(' ', '');
  bool get _ready => _method != null;
  bool _current(int epoch) => mounted && _epoch == epoch;

  @override
  void initState() {
    super.initState();
    _loadPrefs();
    _loadHistory();
    _loadLocal();
  }

  Future<void> _loadHistory() async {
    final entries = await _store.loadSorted();
    if (mounted) setState(() => _entries = entries);
  }

  Future<void> _loadPrefs() async {
    try {
      final settings = await AppSettings.load();
      if (!mounted) return;
      setState(() {
        _settings = settings;
        _relayOnly = settings.relayOnly;
        _serverCtrl.text = settings.signalingUrl;
        _apiKeyCtrl.text = settings.apiKey;
        if (_deviceIdCtrl.text.isEmpty) {
          _deviceIdCtrl.text = settings.lastDeviceId;
        }
      });
    } catch (_) {
      if (mounted) setState(() => _error = L10n.t('access.storage'));
    }
  }

  void _reset() {
    _epoch++;
    _method = null;
    _access = null;
    _caps = null;
    _trust = null;
    _local = null;
    _days = 0;
    _error = null;
    _reveal = false;
    _accessCodeCtrl.clear();
  }

  List<_Method> get _options {
    if (_local != null) {
      return [
        _Method.lan,
        if (_localTrust != null) _Method.lanTrustMethod,
        _Method.request,
      ];
    }
    final caps = _caps;
    if (caps == null) return [];
    final modern = caps.supported && _access!.secure;
    return [
      if ((modern || caps.legacyAccount) &&
          AccountScope.owns(
              _id, _settings!.signalingUrl, _settings!.apiKeyOrNull))
        _Method.owner,
      if (modern && (_trust?.permits(_role) ?? false)) _Method.trust,
      if (caps.code && (caps.supported || caps.legacy)) _Method.code,
      if (modern && caps.password) _Method.password,
      if (modern && caps.requests) _Method.request,
      if (!caps.code && modern) _Method.invite,
    ];
  }

  Future<void> _prepare() async {
    if (_connecting) return;
    FocusScope.of(context).unfocus();
    setState(_reset);
    final address = LanEndpoint.parse(_target);
    if (address != null) {
      setState(() {
        _local = address;
        _method = _Method.lan;
      });
      await _loadLocal();
      return;
    }
    final settings = _settings;
    if (!RegExp(r'^\d{9}$').hasMatch(_id)) {
      setState(() => _error = L10n.t('access.badTarget'));
      return;
    }
    if (settings == null) {
      setState(() => _error = L10n.t('access.storage'));
      return;
    }
    if (_serverCtrl.text.trim() != settings.signalingUrl ||
        _apiKeyCtrl.text.trim() != settings.apiKey ||
        _relayOnly != settings.relayOnly) {
      setState(() => _error = L10n.t('access.unsaved'));
      return;
    }
    final epoch = ++_epoch;
    setState(() {
      _connecting = true;
      _stage = 'access.checking';
    });
    try {
      final access = widget.accessFactory?.call(settings, _id) ??
          DeviceAccess(settings.signalingUrl, _id,
              apiKey: settings.apiKeyOrNull);
      final caps = await access.capabilities();
      if (!_current(epoch)) return;
      if (!caps.online) throw SignalingApiException(409, 'HOST_OFFLINE', '');
      _caps = caps;
      _access = access;
      if (caps.supported && access.secure) {
        try {
          final trust = await access.savedTrust();
          if (!_current(epoch)) return;
          _trust = trust;
        } catch (_) {
          if (!_current(epoch)) return;
          _error = L10n.t('access.storage');
        }
      }
      _method = _options.firstOrNull;
      if (_method == null) {
        _error = L10n.t(access.secure ? 'access.unsupported' : 'access.secure');
      }
    } catch (e) {
      if (_current(epoch)) {
        _error = accessError(e);
        if (accessErrorCode(e) == 'HOST_OFFLINE') {
          unawaited(AccountScope.devices?.reconcile());
        }
      }
    } finally {
      if (_current(epoch)) setState(() => _connecting = false);
    }
  }

  Future<void> _cancelRequest() async {
    final request = _pending;
    final access = _access;
    _timer?.cancel();
    _pending = null;
    final epoch = ++_epoch;
    if (mounted) setState(() => _connecting = false);
    if (request == null || access == null) return;
    try {
      await access.cancel(request);
    } catch (_) {
      if (_current(epoch)) setState(() => _error = L10n.t('access.cooldown'));
    }
  }

  int get _remaining =>
      ((_pending!.expires.difference(DateTime.now()).inMilliseconds + 999) ~/
              1000)
          .clamp(0, 60);

  Future<AccessTicket?> _approval(DeviceAccess access, int epoch) async {
    final request = await access.requestApproval(_caps!, _role, _days);
    if (!_current(epoch)) {
      await access.cancel(request);
      return null;
    }
    setState(() => _pending = request);
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_current(epoch)) setState(() {});
    });
    while (_current(epoch) && _remaining > 0) {
      await Future<void>.delayed(const Duration(seconds: 2));
      if (!_current(epoch)) return null;
      final ticket = await access.poll(request, active: () => _current(epoch));
      if (ticket != null) return ticket;
    }
    if (!_current(epoch)) return null;
    throw SignalingApiException(410, 'REQUEST_EXPIRED', '');
  }

  Future<void> _connect() async {
    if (_connecting || !_ready) return;
    FocusScope.of(context).unfocus();
    final method = _method!;
    final epoch = ++_epoch;
    final role = _role;
    if (method == _Method.password && !validPassword(_accessCodeCtrl.text)) {
      setState(() => _error = L10n.t('access.passwordHint'));
      return;
    }
    var code = method == _Method.password
        ? _accessCodeCtrl.text
        : _accessCodeCtrl.text.trim();
    final invitation = (method == _Method.code || method == _Method.invite) &&
        code.startsWith('QDI1-');
    final local = _local;
    ConnectionLogAttempt? attempt;
    setState(() {
      _connecting = true;
      _error = null;
      _stage = 'connect.verifying';
      _reveal = false;
      _accessCodeCtrl.clear();
    });
    try {
      if (local != null) {
        final grant = switch (method) {
          _Method.lanTrustMethod => await local.trusted(_localTrust!),
          _Method.request => await local.pair(role, _days, _reviewLan),
          _Method.lan => await local.authorize(code),
          _ => throw StateError('Invalid local connection method'),
        };
        if (method == _Method.request && _days > 0) await _loadLocal();
        if (!_current(epoch) || !mounted) return;
        await Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => RemotePage(
                signalingUrl: local.url,
                lan: grant,
                deviceId: grant.device,
                signalToken: grant.token,
                accessCode: grant.sessionCode,
                restricted:
                    grant.role != null && grant.role != SessionRole.control,
                iceServers: const [],
                initialRole: role,
                invitation: true)));
        return;
      }
      final settings = _settings!;
      final access = _access!;
      final account = AccountScope.current;
      final session = account?.sessionEpoch;
      final id = access.device;
      if (!invitation) {
        attempt = ConnectionLogAttempt.capture(
            account: account,
            signalingUrl: settings.signalingUrl,
            apiKey: settings.apiKeyOrNull,
            deviceId: id);
      }
      final api =
          SignalingApi(settings.signalingUrl, apiKey: settings.apiKeyOrNull);
      String token;
      SessionRole? ceiling;
      if (method == _Method.owner && _caps!.legacyAccount) {
        final catalog = AccountScope.devices;
        if (catalog == null || !identical(catalog.account, account)) return;
        code = await catalog.legacyAccessCode(id);
        if (!_current(epoch) || account?.sessionEpoch != session) return;
        token = await api.verifyAccessCode(id, code);
      } else if (method == _Method.code || method == _Method.invite) {
        if (code.isEmpty || (method == _Method.invite && !invitation)) {
          throw SignalingApiException(400, 'INVALID_CODE', '');
        }
        token = await api.verifyAccessCode(id, code);
        ceiling = api.inviteRole;
      } else {
        final ticket = switch (method) {
          _Method.owner => await access.owner(account!, role),
          _Method.password => await access.signIn(_caps!, role, password: code),
          _Method.trust => await access.signIn(_caps!, role, trust: _trust!),
          _Method.request => await _approval(access, epoch),
          _ => null,
        };
        if (ticket == null || !_current(epoch)) return;
        _timer?.cancel();
        _pending = null;
        if (ticket.trust != null) _trust = ticket.trust;
        code = ticket.code;
        token = ticket.token;
        ceiling = ticket.role;
      }
      if (!_current(epoch)) return;
      setState(() => _stage = 'connect.ice');
      final ice = await api.getIceServers();
      if (!_current(epoch)) return;
      if (method == _Method.owner &&
          (!identical(AccountScope.current, account) ||
              !(account?.isLoggedIn ?? false) ||
              account?.sessionEpoch != session)) {
        return;
      }
      if (!invitation) await AppSettings.remember(id);
      if (!_current(epoch) || !mounted) return;
      await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => RemotePage(
              signalingUrl: settings.signalingUrl,
              deviceId: id,
              accessCode: code,
              signalToken: token,
              iceServers: ice,
              relayOnly: settings.relayOnly,
              initialRole: api.authorizedRole(role),
              restricted: ceiling != null && ceiling != SessionRole.control,
              connectionLog: attempt,
              invitation: invitation)));
      await _loadHistory();
    } catch (e) {
      if (!_current(epoch)) return;
      if (e is SignalingApiException && e.code == 'TRUST_INVALID') {
        _trust = null;
        _method = null;
        try {
          await _access?.forget();
        } catch (_) {}
      }
      if (local == null && accessErrorCode(e) == 'HOST_OFFLINE') {
        unawaited(AccountScope.devices?.reconcile());
      }
      await attempt?.finish(failureCode: accessErrorCode(e));
      if (!_current(epoch)) return;
      _error = local != null
          ? L10n.t(e is LanApprovalDisabled
              ? 'access.lanNotAllowed'
              : e is LanReviewRejected || e is TimeoutException
                  ? 'access.lanReviewTimeout'
                  : method == _Method.lanTrustMethod
                      ? 'access.lanUnavailable'
                      : 'access.lanError')
          : invitation && !isPresenceError(e)
              ? L10n.t('invite.invalid')
              : accessError(e);
    } finally {
      if (_current(epoch)) {
        _timer?.cancel();
        setState(() {
          _connecting = false;
          _pending = null;
        });
      }
      await attempt?.finish();
    }
  }

  Future<void> _saveSettings() async {
    if (!AppSettings.isSecureSignalingUrl(_serverCtrl.text)) {
      setState(() => _error = L10n.t('connect.secureServerRequired'));
      return;
    }
    setState(() {
      _reset();
      _connecting = true;
    });
    try {
      await AppSettings.save(
          signalingUrl: _serverCtrl.text.trim(),
          relayOnly: _relayOnly,
          apiKey: _apiKeyCtrl.text.trim());
      await _loadPrefs();
      if (mounted && _error == null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(L10n.t('account.saved'))));
      }
    } catch (_) {
      if (mounted) setState(() => _error = L10n.t('access.storage'));
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  void _select(_Method value) {
    _accessCodeCtrl.clear();
    _method = value;
    _error = null;
    _days = 0;
    _reveal = false;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final options = _options;
    final method = _method;
    final input = const [
      _Method.code,
      _Method.invite,
      _Method.password,
      _Method.lan
    ].contains(method);
    final ready = method != null && options.contains(method);
    return SingleChildScrollView(
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 28),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(L10n.t('connect.title'), style: theme.textTheme.titleLarge),
          const SizedBox(height: 16),
          Card(
              child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextField(
                            controller: _deviceIdCtrl,
                            enabled: !_connecting,
                            autocorrect: false,
                            enableSuggestions: false,
                            keyboardType: TextInputType.visiblePassword,
                            textInputAction: TextInputAction.next,
                            onSubmitted: (_) => _prepare(),
                            onChanged: (_) => setState(_reset),
                            decoration: InputDecoration(
                                labelText: L10n.t(
                                    MediaQuery.sizeOf(context).width < 360
                                        ? 'access.targetNarrow'
                                        : 'access.target'),
                                hintText: L10n.t('access.example'),
                                prefixIcon: const Icon(Icons.devices_outlined),
                                suffixIcon: _target.isEmpty
                                    ? null
                                    : IconButton(
                                        icon: const Icon(Icons.clear),
                                        onPressed: _connecting
                                            ? null
                                            : () {
                                                _deviceIdCtrl.clear();
                                                setState(_reset);
                                              }))),
                        if (ready) ...[
                          const SizedBox(height: 16),
                          SegmentedButton<SessionRole>(
                              style: SegmentedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 4)),
                              showSelectedIcon: false,
                              segments: [
                                for (final role in const [
                                  SessionRole.control,
                                  SessionRole.view,
                                  SessionRole.file
                                ])
                                  ButtonSegment(
                                      value: role,
                                      tooltip: roleLabel(role),
                                      label: FittedBox(
                                          fit: BoxFit.scaleDown,
                                          child: Text(
                                              L10n.t('access.${role.name}'))))
                              ],
                              selected: {_role},
                              onSelectionChanged: _connecting
                                  ? null
                                  : (choices) => setState(() {
                                        _role = choices.single;
                                        _select(_options.contains(method)
                                            ? method
                                            : _options.first);
                                      })),
                          const SizedBox(height: 16),
                          if (options.length > 1) ...[
                            DropdownButtonFormField<_Method>(
                                key: ValueKey(method),
                                initialValue: method,
                                isExpanded: true,
                                decoration: InputDecoration(
                                  filled: false,
                                  border: InputBorder.none,
                                  enabledBorder: InputBorder.none,
                                  contentPadding:
                                      const EdgeInsets.symmetric(vertical: 4),
                                  prefixIconConstraints:
                                      const BoxConstraints(minWidth: 32),
                                  prefixIcon: Icon(
                                      switch (method) {
                                        _Method.request =>
                                          Icons.person_add_alt_outlined,
                                        _Method.owner =>
                                          Icons.account_circle_outlined,
                                        _Method.trust ||
                                        _Method.lanTrustMethod =>
                                          Icons.verified_user_outlined,
                                        _ => Icons.vpn_key_outlined,
                                      },
                                      size: 20,
                                      semanticLabel: L10n.t('access.method')),
                                ),
                                items: [
                                  for (final m in options)
                                    DropdownMenuItem(
                                        value: m,
                                        child: FittedBox(
                                            fit: BoxFit.scaleDown,
                                            child: Text(L10n.t(switch (m) {
                                              _Method.lan =>
                                                'access.lanCodeMethod',
                                              _Method.code =>
                                                'access.keyMethod',
                                              _Method.password =>
                                                'access.passwordMethod',
                                              _Method.invite =>
                                                'access.directMethod',
                                              _ => 'access.${m.name}',
                                            })))),
                                ],
                                onChanged: _connecting
                                    ? null
                                    : (value) =>
                                        setState(() => _select(value!))),
                            const SizedBox(height: 12),
                          ],
                          if (method == _Method.request) ...[
                            Text(L10n.t(_local == null
                                ? 'access.requestHint'
                                : 'access.lanApprovalHint')),
                            const SizedBox(height: 12),
                            TrustDuration(
                                days: _days,
                                onChanged: _connecting
                                    ? null
                                    : (days) => setState(() => _days = days!)),
                          ] else if (method == _Method.lanTrustMethod) ...[
                            Text(L10n.t('access.trustUntil', {
                              'role': roleLabel(_localTrust!.role),
                              'date': shortDate(
                                  DateTime.fromMillisecondsSinceEpoch(
                                      _localTrust!.expires * 1000)),
                            })),
                          ] else if (method == _Method.trust) ...[
                            Text(L10n.t('access.trustUntil', {
                              'role': roleLabel(_trust!.role),
                              'date': shortDate(_trust!.expires)
                            })),
                            Align(
                                alignment: Alignment.centerLeft,
                                child: TextButton(
                                    onPressed: _connecting
                                        ? null
                                        : () async {
                                            final epoch = _epoch;
                                            try {
                                              await _access!.forget();
                                              if (_current(epoch)) {
                                                setState(_reset);
                                              }
                                            } catch (_) {
                                              if (_current(epoch)) {
                                                setState(() => _error =
                                                    L10n.t('access.storage'));
                                              }
                                            }
                                          },
                                    child: Text(L10n.t('access.forget')))),
                          ] else if (method == _Method.owner)
                            Text(AccountScope.current?.username ?? ''),
                          if (input) ...[
                            TextField(
                                key: ValueKey(method.name),
                                controller: _accessCodeCtrl,
                                enabled: !_connecting,
                                obscureText: !_reveal,
                                autocorrect: false,
                                enableSuggestions: false,
                                keyboardType: TextInputType.visiblePassword,
                                onSubmitted: (_) => _connect(),
                                decoration: InputDecoration(
                                    labelText: L10n.t('access.${method.name}'),
                                    suffixIcon: IconButton(
                                        icon: Icon(_reveal
                                            ? Icons.visibility_off_outlined
                                            : Icons.visibility_outlined),
                                        tooltip: L10n.t(_reveal
                                            ? 'access.hide'
                                            : 'access.show'),
                                        onPressed: () => setState(
                                            () => _reveal = !_reveal)))),
                            if (method == _Method.lan)
                              Padding(
                                  padding: const EdgeInsets.only(top: 8),
                                  child: Text(L10n.t('access.lanHint'),
                                      style: theme.textTheme.bodySmall)),
                          ],
                        ],
                        if (_error != null)
                          Padding(
                              padding: const EdgeInsets.only(top: 10),
                              child: Text(_error!,
                                  style: TextStyle(
                                      color: theme.colorScheme.error))),
                        const SizedBox(height: 16),
                        if (_pending != null) ...[
                          Text(L10n.t('access.waiting', {'n': _remaining})),
                          LinearProgressIndicator(value: _remaining / 60),
                          TextButton(
                              onPressed: _cancelRequest,
                              child: Text(L10n.t('common.cancel'))),
                        ] else
                          FilledButton.icon(
                              onPressed: _connecting
                                  ? null
                                  : ready
                                      ? _connect
                                      : _prepare,
                              icon: _connecting
                                  ? const SizedBox.square(
                                      dimension: 16,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2))
                                  : Icon(!ready
                                      ? Icons.arrow_forward
                                      : method == _Method.request
                                          ? Icons.send_outlined
                                          : Icons.cast),
                              label: Text(L10n.t(_connecting
                                  ? _stage
                                  : !ready
                                      ? 'access.next'
                                      : method == _Method.request
                                          ? 'access.requestSend'
                                          : _role == SessionRole.view
                                              ? 'access.viewer'
                                              : _role == SessionRole.file
                                                  ? 'access.files'
                                                  : 'access.connect'))),
                      ]))),
          if (_local != null || _localRecords.isNotEmpty)
            ListTile(
                leading: const Icon(Icons.lan_outlined),
                title: Text(L10n.t('access.lanTrusted')),
                trailing: const Icon(Icons.chevron_right),
                onTap: _connecting
                    ? null
                    : () async {
                        await Navigator.of(context).push(
                            MaterialPageRoute<void>(
                                builder: (_) => const LocalTrustPage()));
                        if (mounted) await _loadLocal();
                      }),
          if (_entries.isNotEmpty) ...[
            const SizedBox(height: 20),
            Text(L10n.t('connect.recentAndFav'),
                style: theme.textTheme.titleMedium),
            for (final entry in _entries) _buildHistoryTile(entry),
          ],
          const SizedBox(height: 16),
          ExpansionTile(
              leading: const Icon(Icons.dns_outlined),
              title: Text(L10n.t('connect.serverSettings')),
              childrenPadding: const EdgeInsets.all(12),
              children: [
                TextField(
                    controller: _serverCtrl,
                    enabled: !_connecting,
                    keyboardType: TextInputType.url,
                    onChanged: (_) {
                      _apiKeyCtrl.clear();
                      setState(_reset);
                    },
                    decoration: InputDecoration(
                        labelText: L10n.t('connect.serverUrl'))),
                const SizedBox(height: 12),
                TextField(
                    controller: _apiKeyCtrl,
                    onChanged: (_) => setState(_reset),
                    enabled: !_connecting,
                    obscureText: true,
                    enableSuggestions: false,
                    autocorrect: false,
                    decoration:
                        InputDecoration(labelText: L10n.t('connect.apiKey'))),
                SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: Text(L10n.t('connect.relayOnly')),
                    subtitle: Text(L10n.t('connect.relayOnlyHint')),
                    value: _relayOnly,
                    onChanged: _connecting || _settings == null
                        ? null
                        : (value) => setState(() {
                              if (_local == null) _reset();
                              _relayOnly = value;
                            })),
                const SizedBox(height: 12),
                FilledButton.tonal(
                    onPressed: _connecting ? null : _saveSettings,
                    child: Text(L10n.t('account.save'))),
              ]),
        ]));
  }

  Future<void> _recent(ConnectionEntry entry, SessionRole role) async {
    if (_connecting) return;
    _deviceIdCtrl.text = entry.deviceId;
    _role = role;
    _scroll.jumpTo(0);
    await _prepare();
  }

  Widget _buildHistoryTile(ConnectionEntry e) {
    final title = e.name.isNotEmpty ? e.name : e.deviceId;
    return Dismissible(
      key: ValueKey(e.deviceId),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        color: Theme.of(context).colorScheme.errorContainer,
        child: const Icon(Icons.delete_outline),
      ),
      onDismissed: (_) async {
        await _store.remove(e.deviceId);
        await _loadHistory();
      },
      child: ListTile(
        contentPadding: EdgeInsets.zero,
        leading: IconButton(
          icon: Icon(
            e.favorite ? Icons.star : Icons.star_border,
            color: e.favorite ? Colors.amber : null,
          ),
          tooltip: e.favorite
              ? L10n.t('connect.unfavorite')
              : L10n.t('connect.favorite'),
          onPressed: () async {
            await _store.toggleFavorite(e.deviceId);
            await _loadHistory();
          },
        ),
        title: Text(title),
        subtitle: e.name.isNotEmpty ? Text(e.deviceId) : null,
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          IconButton(
            tooltip: L10n.t('file.transfer'),
            icon: const Icon(Icons.folder_copy_outlined),
            onPressed: _connecting ? null : () => _recent(e, SessionRole.file),
          ),
          IconButton(
            tooltip: L10n.t('remote.view'),
            icon: const Icon(Icons.visibility_outlined),
            onPressed: _connecting ? null : () => _recent(e, SessionRole.view),
          ),
        ]),
        onTap: () => _recent(e, SessionRole.control),
      ),
    );
  }

  @override
  void dispose() {
    ++_epoch;
    _timer?.cancel();
    if (_pending != null) {
      unawaited(_access!.cancel(_pending!).catchError((Object _) {}));
    }
    _scroll.dispose();
    _deviceIdCtrl.dispose();
    _accessCodeCtrl.dispose();
    _serverCtrl.dispose();
    _apiKeyCtrl.dispose();
    super.dispose();
  }
}
