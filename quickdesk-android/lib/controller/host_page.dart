/// host_page.dart - 被控端页面：展示设备 ID/访问码、权限引导、上线开关
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../core/app_settings.dart';
import '../api/device_access.dart';
import '../protocol/signaling/lan.dart';
import 'host_access.dart';
import 'local_access.dart';
import '../host/host_controller.dart';
import '../host/host_credential_store.dart';
import '../host/lan_storage.dart';
import '../host/input_injector.dart';
import '../l10n/app_strings.dart';
import '../protocol/host_session.dart';

class HostPage extends StatefulWidget {
  const HostPage({super.key});

  @override
  State<HostPage> createState() => _HostPageState();
}

class _HostPageState extends State<HostPage> with WidgetsBindingObserver {
  static const _network = MethodChannel('quickdesk/host_network');
  HostController? _controller;
  HostStatus _status = HostStatus(stage: HostStage.idle);
  bool _busy = false;
  bool _starting = false;
  bool _reveal = false;
  bool _codeEnabled = true;
  bool _approval = false;
  bool _retaining = false;
  int _configuration = 0;
  Future<void> _configurationWork = Future<void>.value();
  String? _serverScope;
  final List<StreamSubscription<HostStatus>> _subs = [];

  final InputInjector _injector = InputInjector();
  bool _shizukuRunning = false;
  bool _shizukuAvailable = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _network.setMethodCallHandler((call) async {
      if (call.method == 'available' && mounted) {
        _controller?.wake();
      }
    });
    AppSettings.changes.addListener(_init);
    _init();
    _injector.setShizukuPermissionResultHandler((granted) async {
      if (granted) await _injector.bindShizuku();
      await _refreshShizuku();
    });
    _refreshShizuku();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _controller?.wake();
    }
  }

  Future<void> _refreshShizuku() async {
    final running = await _injector.isShizukuRunning();
    final available = await _injector.isShizukuAvailable();
    if (!mounted) {
      return;
    }
    setState(() {
      _shizukuRunning = running;
      _shizukuAvailable = available;
    });
  }

  Future<void> _enableShizuku() async {
    final hasPerm = await _injector.hasShizukuPermission();
    if (hasPerm) {
      await _injector.bindShizuku();
      await _refreshShizuku();
    } else {
      await _injector.requestShizukuPermission();
      // 结果经 setShizukuPermissionResultHandler 异步回调刷新
    }
  }

  void _init() {
    final generation = ++_configuration;
    _starting = false;
    if (mounted) setState(() => _busy = true);
    _configurationWork = _configurationWork
        .catchError((Object _) {})
        .then((_) async {
          final settings = await AppSettings.load();
          if (!mounted || generation != _configuration) {
            return;
          }
          final scope = HostCredentialStore.scopeFor(
            settings.signalingUrl,
            settings.apiKeyOrNull,
          );
          if (scope == _serverScope && _controller != null) {
            setState(() => _busy = false);
            return;
          }
          final old = _controller;
          _controller = null;
          for (final sub in _subs) {
            await sub.cancel();
          }
          _subs.clear();
          await old?.stop();
          old?.dispose();
          if (!mounted || generation != _configuration) {
            return;
          }
          WakelockPlus.disable();
          final controller = HostController(
            signalingUrl: settings.signalingUrl,
            apiKey: settings.apiKeyOrNull,
          );
          _controller = controller;
          _serverScope = scope;
          _codeEnabled = true;
          _reveal = false;
          _subs.add(
            controller.onStatus.listen((status) {
              if (!mounted || !identical(_controller, controller)) {
                return;
              }
              setState(() {
                if (status.peerCount > 0 || status.stage != _status.stage ||
                    status.accessCode != _status.accessCode) {
                  _reveal = false;
                }
                _status = status;
              });
              if (status.stage == HostStage.online) {
                WakelockPlus.enable();
              } else if (status.stage == HostStage.idle ||
                  status.stage == HostStage.error) {
                WakelockPlus.disable();
              }
            }),
          );
          final creds = await controller.loadCredentials();
          if (!mounted || generation != _configuration) {
            return;
          }
          setState(() {
            _busy = false;
            _status = HostStatus(
              stage: HostStage.idle,
              deviceId: creds.deviceId,
              accessCode: creds.rotationPending ? null : creds.accessCode,
            );
          });
        })
        .catchError((Object _) {
          if (mounted && generation == _configuration) {
            setState(() {
              _busy = false;
              _status = HostStatus(
                stage: HostStage.error,
                message: L10n.t('account.storageFailed'),
              );
            });
          }
        });
  }

  Future<void> _chooseLan() async {
    if (_controller == null || _busy || _active) return;
    final generation = _configuration;
    setState(() => _busy = true);
    bool keepLocal = false;
    bool approval = false;
    List<String> addresses = [];
    try {
      addresses = await LanEndpoint.interfaces();
    } catch (_) { /* network guidance below */ }
    try {
      keepLocal = await const LanStorage().retained;
    } catch (_) {
      if (!mounted || generation!=_configuration) return;
      setState(()=>_busy=false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(L10n.t('access.storage'))));
      return;
    }
    if (!mounted || generation != _configuration) return;
    setState(() => _busy = false);
    if (addresses.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(L10n.t('access.noNetwork'))));
      return;
    }
    String ip = addresses.first;
    String port = '53211';
    final local = await showDialog<LanEndpoint>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, update) {
        final endpoint = LanEndpoint.parse('$ip:$port');
        return AlertDialog(
          scrollable: true,
          title: Text(L10n.t('access.hostLan')),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(L10n.t('access.lanDescription')),
            const SizedBox(height: 16),
            DropdownButtonFormField<String>(
              isExpanded: true,
              initialValue: ip,
              decoration: InputDecoration(labelText: L10n.t('access.lanAddress')),
              items: [for (final address in addresses.toSet())
                DropdownMenuItem(value: address, child: Text(address))],
              onChanged: (v) => update(() => ip = v!),
            ),
            const SizedBox(height: 12),
            TextFormField(
              initialValue: port,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly,LengthLimitingTextInputFormatter(5)],
              onChanged: (v) => update(() => port = v),
              decoration: InputDecoration(labelText: L10n.t('access.lanPort'),helperText:'1024–65535'),
            ),
            SwitchListTile.adaptive(contentPadding:EdgeInsets.zero,
              title:Text(L10n.t('access.keepLan')), subtitle:Text(L10n.t('access.keepLanHint')),
              value:keepLocal,onChanged:(value)=>update(()=>keepLocal=value)),
            SwitchListTile.adaptive(contentPadding:EdgeInsets.zero,
              title:Text(L10n.t('access.lanApproval')), subtitle:Text(L10n.t('access.lanApprovalHint')),
              value:approval,onChanged:(value)=>update(()=>approval=value)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx),child:Text(L10n.t('common.cancel'))),
            FilledButton(onPressed: endpoint == null ? null : () => Navigator.pop(ctx,endpoint),
                child: Text(L10n.t('access.startLan'))),
          ],
        );
      }),
    );
    if (mounted && generation == _configuration && local != null) {
      _approval=approval;
      _retaining=keepLocal;
      await _start(local:local,keepLocal:keepLocal);
    }
  }

  Future<void> _start({LanEndpoint? local, bool keepLocal=false}) async {
    if (_controller == null || _busy) {
      return;
    }
    final generation = _configuration;
    setState(() {
      _busy = true;
      _starting = true;
    });
    await _controller!.start(local:local,keepLocal:keepLocal,
      review:local==null||!_approval ? null:(request)async{
        if(!mounted||!_online||generation!=_configuration||_status.peerCount>0||
            WidgetsBinding.instance.lifecycleState!=AppLifecycleState.resumed||
            ModalRoute.of(context)?.isCurrent!=true) {
          return false;
        }
        final confirmed=await reviewLan(context,request,host:true);
        return confirmed && mounted && _online && generation==_configuration && _status.peerCount==0;
      });
    if (mounted && generation == _configuration && _starting) {
      setState(() {
        _starting = false;
        _busy = false;
      });
    }
  }

  Future<void> _stop() async {
    if (_controller == null || (_busy && !_starting)) {
      return;
    }
    final generation = _configuration;
    setState(() {
      _starting = false;
      _busy = true;
    });
    await _controller!.stop();
    if (mounted && generation == _configuration) setState(() => _busy = false);
  }

  Future<void> _setRotation(bool enabled) async {
    if (_busy) return;
    setState(() => _busy=true);
    try {
      await _controller?.setRotation(enabled);
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(L10n.t('access.storage'))));
    } finally {
      if (mounted) setState(()=>_busy=false);
    }
  }

  Future<void> _regenerateCode() async {
    final local = _status.lanAddress != null;
    if (_busy || (_active && !local)) return;
    final generation = _configuration;
    setState(() => _busy = true);
    try {
      if (local) {
        await _controller?.changeLocalCode();
      } else {
        await _controller?.regenerateAccessCode();
      }
    } catch (_) {
      if (mounted && generation == _configuration) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(L10n.t('host.codeFailed'))));
      }
    } finally {
      if (mounted && generation == _configuration) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _disconnectClient(ConnectedHostClient client) async {
    final controller = _controller;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(L10n.t('host.disconnectClient')),
        content: Text(L10n.t('host.disconnectConfirm')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(L10n.t('quality.close')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(L10n.t('host.disconnectClient')),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted && identical(controller, _controller)) {
      await controller?.disconnectClient(
        client.clientId,
        connectedAt: client.connectedAt,
      );
    }
  }

  bool get _online => _status.stage == HostStage.online;
  bool get _active => _online || _status.stage == HostStage.recovering ||
      _status.stage == HostStage.connecting ||
      _status.stage == HostStage.requestingCapture ||
      _status.stage == HostStage.provisioning;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 8),
          _buildStatusCard(scheme),
          const SizedBox(height: 24),

          if (_status.deviceId != null || _status.lanAddress != null) _buildCredentialCard(scheme),
          if (_status.peerCount > 0)
            Text(L10n.t('access.hostProtected'),style:Theme.of(context).textTheme.bodySmall),
          if (_status.peerCount>0 && _status.deviceId!=null && _controller?.managementSecret!=null)
            ListTile(leading:const Icon(Icons.verified_user_outlined),
              title:Text(L10n.t('access.trustList')),
              trailing:const Icon(Icons.chevron_right),
              onTap:(){
                final controller=_controller!;
                final access=DeviceAccess(controller.signalingUrl,_status.deviceId!,apiKey:controller.apiKey);
                final secret=controller.managementSecret!;
                Navigator.of(context).push(MaterialPageRoute<void>(
                  builder:(_)=>TrustedPage(access:access,secret:secret)));
              }),
          if (_status.peerCount==0 && _status.deviceId != null && _controller?.managementSecret != null)
            HostAccessPanel(
              key: ValueKey('$_serverScope:${_status.deviceId}'),
              access: DeviceAccess(_controller!.signalingUrl, _status.deviceId!, apiKey:_controller!.apiKey),
              secret: _controller!.managementSecret!,
              online: _online,
              onCodeEnabled: (enabled) {
                if (mounted) setState(() => _codeEnabled = enabled);
              },
            ),

          const SizedBox(height: 16),
          _buildBackendCard(scheme),
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    L10n.t('host.clients'),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (_status.clients.isEmpty) Text(L10n.t('host.noClients')),
                  for (final client in _status.clients)
                    ListTile(
                      title: Text(
                        client.clientId,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        client.connectedAt
                            .toLocal()
                            .toString()
                            .split('.')
                            .first,
                      ),
                      trailing: IconButton(
                        icon: const Icon(Icons.link_off),
                        tooltip: L10n.t('host.disconnectClient'),
                        onPressed: _busy
                            ? null
                            : () => _disconnectClient(client),
                      ),
                    ),
                ],
              ),
            ),
          ),

          if (_status.stage == HostStage.needAccessibility) ...[
            const SizedBox(height: 16),
            _buildAccessibilityPrompt(scheme),
          ],

          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: _active && _starting ? _stop : _busy ? null : (_active ? _stop : _start),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 16),
            ),
            icon: _busy && !_starting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(_active ? Icons.stop : Icons.play_arrow),
            label: Text(L10n.t(_active ? (_status.lanAddress != null ? 'access.stopLan' : 'host.stop') : 'host.start')),
          ),
          if (!_active) ...[
            const SizedBox(height:8),
            OutlinedButton.icon(
              icon:const Icon(Icons.lan_outlined),
              label:Text(L10n.t('access.hostLan')),
              onPressed:_busy ? null : _chooseLan,
            ),
          ],

          if (_status.lanAddress != null || !_active)
            ListTile(leading:const Icon(Icons.verified_user_outlined),
              title:Text(L10n.t('access.lanTrusted')),
              trailing:const Icon(Icons.chevron_right),
              onTap:_busy || _controller==null ?null:(){
                final controller=_controller!;
                Navigator.of(context).push(MaterialPageRoute<void>(
                  builder:(_)=>LocalTrustPage(onRevoke:controller.revokeLocal)));
              }),
          if (_status.message != null) ...[
            const SizedBox(height: 12),
            Text(
              _status.message!,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: _status.stage == HostStage.error
                    ? scheme.error
                    : scheme.outline,
              ),
            ),
          ],

          const SizedBox(height: 24),
          Text(
            L10n.t('host.hint'),
            style: TextStyle(fontSize: 12, color: scheme.outline),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusCard(ColorScheme scheme) {
    final (icon, color, text) = switch (_status.stage) {
      HostStage.online when _status.peerCount > 0 => (
        Icons.cast_connected,
        scheme.primary,
        L10n.t('host.controlling', {'n': _status.peerCount}),
      ),
      HostStage.online => (
        Icons.wifi_tethering,
        scheme.primary,
        L10n.t(_status.lanAddress != null ? 'access.lanWaiting' : 'host.online'),
      ),
      HostStage.recovering => (
        Icons.sync,
        scheme.tertiary,
        L10n.t('host.recovering'),
      ),
      HostStage.error => (
        Icons.error_outline,
        scheme.error,
        L10n.t('host.offline'),
      ),
      HostStage.idle => (
        Icons.cloud_off,
        scheme.outline,
        L10n.t('host.notStarted'),
      ),
      _ => (Icons.hourglass_top, scheme.tertiary, L10n.t('host.preparing')),
    };

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Row(
          children: [
            Icon(icon, size: 36, color: color),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    L10n.t('host.statusTitle'),
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    text,
                    style: Theme.of(context).textTheme.titleMedium
                        ?.copyWith(color: color),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCredentialCard(ColorScheme scheme) {
    final local = _status.lanAddress != null;
    final enabled = local || _codeEnabled;
    final code = _status.accessCode;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _credRow(L10n.t(local ? 'access.lanAddress' : 'host.deviceId'),
                _status.lanAddress ?? _status.deviceId!, canCopy: true),
            const Divider(height: 24),
            _credRow(L10n.t(local ? 'access.lan' : 'access.accessCode'),
              !enabled ? L10n.t('access.off') : code ?? L10n.t('host.accessCodeUnset'),
              canCopy: enabled && code != null, sensitive:enabled && code!=null,
              refresh:enabled),
            const SizedBox(height:8),
            if(local) Text(L10n.t(_approval?'access.lanAllowed':'access.lanDisabled')),
            Text(L10n.t(local ? (_retaining?'access.lanRemembered':'access.lanDescription'):'host.rotateHint'),
              style: Theme.of(context).textTheme.bodySmall),
            if (!local && enabled) SwitchListTile.adaptive(
              contentPadding:EdgeInsets.zero,
              title:Text(L10n.t('access.rotate')),
              subtitle:Text(L10n.t('access.rotateHint')),
              value:_controller?.rotateAfterLast ?? false,
              onChanged:_busy||_status.peerCount>0?null:_setRotation,
            ),
          ],
        ),
      ),
    );
  }

  Widget _credRow(String label, String value,
      {required bool canCopy, bool sensitive = false, bool refresh = false}) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children:[
      Text(label, style: Theme.of(context).textTheme.labelMedium),
      const SizedBox(height: 4),
      Row(children:[
        Expanded(child:Text(
          sensitive && !_reveal ? '••••••' : value,
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        )),
        if (sensitive) IconButton(
          tooltip: L10n.t(_reveal?'access.hide':'access.show'),
          onPressed:_status.peerCount>0?null:()=>setState(()=>_reveal=!_reveal),
          icon:Icon(_reveal?Icons.visibility_off_outlined:Icons.visibility_outlined),
        ),
        if (canCopy) IconButton(
          tooltip:L10n.t('common.copy'),
          onPressed: sensitive && _status.peerCount>0 ? null:() async {
            await Clipboard.setData(ClipboardData(text:value));
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                content:Text(L10n.t('common.copied',{'label':label})),
                duration:const Duration(seconds:1)));
            }
          },
          icon:const Icon(Icons.copy_outlined),
        ),
        if (refresh) IconButton(
          tooltip:L10n.t('host.regenCode'),
          onPressed:(_active && _status.lanAddress==null)||_busy||_controller==null||_status.peerCount>0?null:_regenerateCode,
          icon:const Icon(Icons.refresh),
        ),
      ]),
    ]);
  }

  Widget _buildBackendCard(ColorScheme scheme) {
    final (label, desc) = _shizukuAvailable
        ? (L10n.t('host.backendShizuku'), L10n.t('host.backendShizukuDesc'))
        : (L10n.t('host.backendA11y'), L10n.t('host.backendA11yDesc'));

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  _shizukuAvailable ? Icons.bolt : Icons.touch_app,
                  color: _shizukuAvailable ? scheme.primary : scheme.outline,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        L10n.t('host.inputMethod', {'label': label}),
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        desc,
                        style: TextStyle(fontSize: 12, color: scheme.outline),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (!_shizukuAvailable) ...[
              const SizedBox(height: 8),
              if (_shizukuRunning)
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.tonal(
                    onPressed: _enableShizuku,
                    child: Text(L10n.t('host.enableShizuku')),
                  ),
                )
              else
                Text(
                  L10n.t('host.shizukuHint'),
                  style: TextStyle(fontSize: 12, color: scheme.outline),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildAccessibilityPrompt(ColorScheme scheme) {
    return Card(
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.accessibility_new, color: scheme.onErrorContainer),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    L10n.t('host.a11yTitle'),
                    style: TextStyle(
                      color: scheme.onErrorContainer,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              L10n.t('host.a11yDesc'),
              style: TextStyle(color: scheme.onErrorContainer, fontSize: 13),
            ),
            const SizedBox(height: 12),
            FilledButton.tonal(
              onPressed: () => _controller?.openAccessibilitySettings(),
              child: Text(L10n.t('host.a11yGo')),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    ++_configuration;
    WidgetsBinding.instance.removeObserver(this);
    _network.setMethodCallHandler(null);
    AppSettings.changes.removeListener(_init);
    for (final s in _subs) {
      s.cancel();
    }
    _controller?.dispose();
    WakelockPlus.disable();
    super.dispose();
  }
}
