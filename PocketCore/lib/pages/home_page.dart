import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:v2ray_box/v2ray_box.dart';

import '../localization.dart';
import '../node_library.dart';
import 'config_editor_page.dart';

class HomePage extends StatefulWidget {
  final V2rayBox v2rayBox;
  final bool visible;
  const HomePage({super.key, required this.v2rayBox, this.visible = true});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  VpnStatus _status = VpnStatus.stopped;
  VpnStats _stats = const VpnStats();
  VpnMode _mode = VpnMode.vpn;
  String _coreEngine = 'xray';
  TotalTraffic _totalTraffic = const TotalTraffic();

  NodeLibrary _library = NodeLibrary.empty();
  bool _importing = false;
  bool _writing = false;
  bool _loaded = false;
  final _search = TextEditingController();
  int? _source;
  bool _sortByPing = false;
  List<VpnConfig> _configs = [];
  VpnConfig? _selectedConfig;

  StreamSubscription<VpnStatus>? _statusSub;
  StreamSubscription<Map<String, dynamic>>? _alertSub;
  StreamSubscription<VpnStats>? _statsSub;
  StreamSubscription<Map<String, dynamic>>? _pingResultsSub;
  Timer? _trafficTimer;
  int _pingRunId = 0;
  bool _pingAllInProgress = false;
  bool _proxyProbeInProgress = false;
  Map<String, bool?> _proxyEndpointStatus = {};

  late AnimationController _pulseCtrl;
  late Animation<double> _pulseAnim;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _pulseCtrl = AnimationController(
      duration: const Duration(seconds: 2),
      vsync: this,
    )..repeat(reverse: true);
    _pulseAnim = Tween<double>(
      begin: 0.8,
      end: 1.0,
    ).animate(CurvedAnimation(parent: _pulseCtrl, curve: Curves.easeInOut));
    _load();
  }

  @override
  void didUpdateWidget(HomePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible && !oldWidget.visible) unawaited(_refreshRuntimeState());
  }

  Future<void> _load() async {
    await _loadConfigs();
    await _refreshRuntimeState();
    if (!mounted) return;
    _startWatching();
    if (mounted) setState(() {});
  }

  Future<void> _refreshRuntimeState() async {
    final mode = await widget.v2rayBox.getServiceMode();
    final link = _selectedConfig?.link;
    final core = link == null
        ? await widget.v2rayBox.getCoreEngine()
        : await widget.v2rayBox.resolveEngine(link);
    if (!mounted || link != _selectedConfig?.link) return;
    setState(() {
      _mode = mode;
      _coreEngine = core;
    });
  }

  List<_LocalProxyEndpoint> _proxyEndpointsForCurrentCore() {
    final core = _coreEngine.toLowerCase();
    if (core == 'singbox') {
      return [
        _LocalProxyEndpoint(
          label: 'SOCKS5',
          uri: 'socks5://127.0.0.1:10808',
          note: context.tr('sing-box mixed inbound'),
        ),
        _LocalProxyEndpoint(
          label: 'HTTP',
          uri: 'http://127.0.0.1:10808',
          note: context.tr('sing-box mixed inbound'),
        ),
      ];
    }
    return [
      _LocalProxyEndpoint(
        label: 'SOCKS5',
        uri: 'socks5://127.0.0.1:10808',
        note: context.tr('xray socks inbound'),
      ),
      _LocalProxyEndpoint(
        label: 'HTTP',
        uri: 'http://127.0.0.1:10809',
        note: context.tr('xray http inbound'),
      ),
    ];
  }

  Future<bool> _isLocalPortReady(int port) async {
    Socket? socket;
    try {
      socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        port,
        timeout: const Duration(milliseconds: 800),
      );
      return true;
    } catch (_) {
      return false;
    } finally {
      socket?.destroy();
    }
  }

  Future<void> _probeLocalProxyEndpoints() async {
    if (_proxyProbeInProgress) return;
    await _refreshRuntimeState();
    final endpoints = _proxyEndpointsForCurrentCore();

    setState(() {
      _proxyProbeInProgress = true;
      _proxyEndpointStatus = {};
    });

    try {
      final result = <String, bool?>{};
      for (final endpoint in endpoints) {
        final uri = Uri.parse(endpoint.uri);
        result[endpoint.uri] = await _isLocalPortReady(uri.port);
      }
      if (!mounted) return;
      setState(() => _proxyEndpointStatus = result);
    } finally {
      if (mounted) {
        setState(() => _proxyProbeInProgress = false);
      }
    }
  }

  Future<void> _copyProxyEndpoint(String uri) async {
    await Clipboard.setData(ClipboardData(text: uri));
    if (!mounted) return;
    _snack(context.tr('{uri} copied', {'uri': uri}));
  }

  void _install(NodeLibrary value) {
    _library = value;
    _configs = value.profiles.values.map((e) => e.config).toList();
    _selectedConfig = _configs.where((node) => node.isSelected).firstOrNull;
    if (!_library.subscriptions.containsKey(_source)) _source = null;
  }

  Future<void> _loadConfigs() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    try {
      _install(NodeLibrary.decode(prefs.getString('vpn_configs')));
      _loaded = true;
    } catch (_) {
      _snack(
        context.tr('Cannot read saved nodes. Storage was left unchanged.'),
      );
    }
  }

  Future<void> _saveConfigs() async {
    if (_writing || !_loaded) return;
    final prefs = await SharedPreferences.getInstance();
    if (!_writing &&
        !await prefs.setString('vpn_configs', _library.encode()) &&
        mounted) {
      _snack(context.tr('Save failed'));
    }
  }

  Future<bool> _commit(NodeLibrary next) async {
    if (_writing || !_loaded || !mounted) return false;
    if (_status != VpnStatus.stopped &&
        _selectedConfig != null &&
        !next.profiles.containsKey(_selectedConfig!.link)) {
      _snack(context.tr('Disconnect before removing the active node.'));
      return false;
    }
    _writing = true;
    try {
      await _cancelPingOperations();
      final prefs = await SharedPreferences.getInstance();
      if (!await prefs.setString('vpn_configs', next.encode())) {
        throw StateError('Save failed');
      }
      if (!mounted) return false;
      final before = _selectedConfig?.link;
      setState(() => _install(next));
      if (_selectedConfig?.link != before) unawaited(_refreshRuntimeState());
      return true;
    } catch (_) {
      if (mounted) _snack(context.tr('Save failed'));
      return false;
    } finally {
      _writing = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_refreshRuntimeState());
      if (_mode == VpnMode.proxy && _status == VpnStatus.started) {
        unawaited(_probeLocalProxyEndpoints());
      }
      return;
    }

    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(_cancelPingOperations(resetLoading: true, persist: true));
    }
  }

  Future<void> _cancelPingOperations({
    bool resetLoading = true,
    bool persist = false,
  }) async {
    _pingRunId++;
    _pingAllInProgress = false;
    await _pingResultsSub?.cancel();
    _pingResultsSub = null;

    if (!resetLoading) return;
    var changed = false;
    for (final c in _configs) {
      if (c.ping == -2) {
        c.ping = -1;
        changed = true;
      }
    }
    if (changed && mounted) {
      setState(() {});
    }
    if (changed && persist) {
      await _saveConfigs();
    }
  }

  void _startWatching() {
    _alertSub = widget.v2rayBox.watchAlerts().listen((event) {
      if (!mounted) return;
      if (event['status'] == 'Stopped') {
        setState(() => _status = VpnStatus.stopped);
      }
      final notice = switch (event['alert']) {
        'RequestNotificationPermission' => context.tr(
          'Enable notifications for PocketCore and try again.',
        ),
        'RequestVPNPermission' => context.tr('VPN permission required'),
        _ => event['message']?.toString() ?? context.tr('Failed to connect'),
      };
      _snack(notice);
    });
    _statusSub = widget.v2rayBox.watchStatus().listen((s) {
      if (!mounted) return;
      setState(() => _status = s);
      if (_mode == VpnMode.proxy && s == VpnStatus.started) {
        unawaited(_probeLocalProxyEndpoints());
      } else if (s != VpnStatus.started && _proxyEndpointStatus.isNotEmpty) {
        setState(() => _proxyEndpointStatus = {});
      }
    });
    _statsSub = widget.v2rayBox.watchStats().listen((s) {
      if (mounted) setState(() => _stats = s);
    });
    _loadTraffic();
    _trafficTimer = Timer.periodic(
      const Duration(seconds: 10),
      (_) => _loadTraffic(),
    );
  }

  Future<void> _loadTraffic() async {
    final t = await widget.v2rayBox.getTotalTraffic();
    if (mounted) setState(() => _totalTraffic = t);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_cancelPingOperations(resetLoading: true, persist: false));
    _statusSub?.cancel();
    _alertSub?.cancel();
    _statsSub?.cancel();
    _trafficTimer?.cancel();
    _search.dispose();
    _pulseCtrl.dispose();
    super.dispose();
  }

  Future<void> _addFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      _snack(context.tr('Clipboard is empty'));
      return;
    }
    await _importText(text);
  }

  Future<bool> _confirm(String title, String message, String action) async {
    return await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(title),
            content: Text(message),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(context.tr('Cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(action),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _importText(String input) async {
    if (_importing || _writing || !_loaded) return;
    final text = input.trim();
    final uri = text.contains(RegExp(r'[\r\n]')) ? null : Uri.tryParse(text);
    final address =
        uri != null &&
            uri.host.isNotEmpty &&
            (uri.scheme == 'https' || uri.scheme == 'http')
        ? uri
        : null;
    setState(() => _importing = true);
    try {
      if (address?.scheme == 'http' &&
          !await _confirm(
            'HTTP',
            context.tr('This address uses unencrypted HTTP. Continue?'),
            context.tr('Continue'),
          )) {
        return;
      }
      final content = address == null
          ? text
          : await downloadSubscription(address);
      if (!mounted) return;
      final parsed = ParsedNodes.parse(content);
      final url = address?.toString();
      final existing = url == null ? null : _library.sourceFor(url);
      final next = _library.update(parsed, url: url);
      final added = next.profiles.keys
          .where((k) => !_library.profiles.containsKey(k))
          .length;
      final removed = _library.profiles.length + added - next.profiles.length;
      final manualAdded = parsed.nodes.keys
          .where(
            (link) => !(_library.profiles[link]?.sources.contains(0) ?? false),
          )
          .length;
      if (url == null && manualAdded == 0) {
        _snack(context.tr('All nodes are already saved.'));
        return;
      }
      final source = url == null ? null : next.sourceFor(url);
      final updating = existing != null;
      var name = next.subscriptions[source]?.name ?? '';
      final accepted = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text(
            context.tr(updating ? 'Update subscription' : 'Import preview'),
          ),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (address != null) ...[
                TextFormField(
                  initialValue: name,
                  maxLength: 48,
                  onChanged: (value) => name = value.trim(),
                  decoration: InputDecoration(
                    labelText: context.tr('Subscription name'),
                  ),
                ),
                Text(
                  context.tr(
                    'The address is saved locally for manual updates.',
                  ),
                ),
                const SizedBox(height: 12),
              ],
              Text(
                context.tr('{valid} valid · {skip} skipped', {
                  'valid': '${parsed.nodes.length}',
                  'skip': '${parsed.skipped}',
                }),
              ),
              Text(
                context.tr('{add} new · {remove} removed', {
                  'add': '$added',
                  'remove': '$removed',
                }),
              ),
              if (removed > 0)
                Text(
                  context.tr('Removed nodes also lose their saved JSON.'),
                  style: const TextStyle(color: Colors.orangeAccent),
                ),
              if (url == null && manualAdded > added)
                Text(
                  context.tr(
                    'Matching subscription nodes will also be kept manually.',
                  ),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(context.tr('Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(context.tr(updating ? 'Update' : 'Import')),
            ),
          ],
        ),
      );
      if (accepted != true || !mounted) return;
      if (source != null) {
        next.subscriptions[source] = Subscription(
          url!,
          DateTime.now(),
          name.isEmpty ? address!.host : name,
        );
      }
      if (await _commit(next) && mounted) {
        setState(() {
          _search.clear();
          _source = source;
        });
        _snack(
          context.tr(updating ? 'Subscription updated' : 'Import complete'),
        );
      }
    } on ImportFailure catch (error) {
      if (mounted) _snack(context.tr(error.message));
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _removeSubscription(int id) async {
    if (_importing || _writing) return;
    final next = _library.removeSource(id);
    final removed = _configs.length - next.profiles.length;
    if (await _confirm(
          context.tr('Remove subscription?'),
          context.tr(
            'Remove {name} and {count} exclusive nodes with their saved JSON? Shared and manual nodes stay.',
            {'name': _library.subscriptions[id]!.name, 'count': '$removed'},
          ),
          context.tr('Delete'),
        ) &&
        mounted) {
      await _commit(next);
    }
  }

  Future<void> _addFromQrScan() async {
    final result = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => const QrScannerPage()),
    );
    if (result == null || result.isEmpty) return;
    await _importText(result);
  }

  Future<void> _addFromTextInput() async {
    var input = '';
    final link = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.tr('Add subscription or node')),
        content: TextField(
          onChanged: (value) => input = value,
          autocorrect: false,
          enableSuggestions: false,
          maxLines: 5,
          decoration: InputDecoration(
            hintText: context.tr('https://... or vless://...'),
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(context.tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, input.trim()),
            child: Text(context.tr('Import')),
          ),
        ],
      ),
    );
    if (link == null || link.isEmpty) return;
    await _importText(link);
  }

  Future<void> _pingConfig(VpnConfig config) async {
    await _cancelPingOperations();
    if (_writing || !mounted) return;
    final i = _configs.indexOf(config);
    if (i < 0) return;
    final runId = ++_pingRunId;
    setState(() => _configs[i].ping = -2);
    try {
      final latency = await widget.v2rayBox.ping(config.link);
      if (!mounted || runId != _pingRunId) return;
      setState(() => _configs[i].ping = latency);
    } catch (_) {
      if (mounted && runId == _pingRunId) {
        setState(() => config.ping = -1);
        _snack(context.tr('Latency test failed'));
      }
    } finally {
      if (mounted && runId == _pingRunId) {
        await _saveConfigs();
      }
    }
  }

  Future<void> _pingAll() async {
    if (_configs.isEmpty || _writing) return;
    if (_pingAllInProgress) return;
    await _cancelPingOperations(resetLoading: false, persist: false);
    final runId = ++_pingRunId;
    _pingAllInProgress = true;

    setState(() {
      for (var c in _configs) {
        c.ping = -2;
      }
    });

    _pingResultsSub = widget.v2rayBox.watchPingResults().listen((r) {
      if (runId != _pingRunId) return;
      final link = r['link'] as String?;
      final latency = (r['latency'] as num?)?.toInt() ?? -1;
      if (link != null && mounted) {
        setState(() {
          _library.profiles[link]?.config.ping = latency;
        });
      }
    });

    try {
      await widget.v2rayBox.pingAll(_configs.map((c) => c.link).toList());
    } catch (_) {
      if (mounted && runId == _pingRunId) {
        _snack(context.tr('Latency test failed'));
      }
    } finally {
      if (runId == _pingRunId) {
        await _pingResultsSub?.cancel();
        _pingResultsSub = null;
        _pingAllInProgress = false;
        for (final c in _configs) {
          if (c.ping == -2) c.ping = -1;
        }
        if (mounted) setState(() {});
        await _saveConfigs();
      }
    }
  }

  void _selectConfig(VpnConfig config) {
    if (_writing) return;
    if (_status != VpnStatus.stopped) {
      _snack(context.tr('Disconnect before switching nodes.'));
      return;
    }
    setState(() {
      for (var c in _configs) {
        c.isSelected = false;
      }
      config.isSelected = true;
      _selectedConfig = config;
    });
    unawaited(_refreshRuntimeState());
    _saveConfigs();
  }

  Future<void> _deleteConfig(VpnConfig config) async {
    if (_importing || _writing) return;
    if (await _confirm(
          context.tr('Delete'),
          context.tr(
            'Delete {name} and its saved JSON? Subscription updates may add the node back.',
            {'name': config.name},
          ),
          context.tr('Delete'),
        ) &&
        mounted) {
      await _commit(_library.removeNode(config.link));
    }
  }

  Future<void> _toggleConnection() async {
    if (_writing) return;
    if (_status == VpnStatus.stopping) {
      return;
    }

    if (_status == VpnStatus.started || _status == VpnStatus.starting) {
      if (mounted) {
        setState(() => _status = VpnStatus.stopping);
      }
      try {
        final stopped = await widget.v2rayBox.disconnect();
        if (!stopped && mounted) setState(() => _status = VpnStatus.started);
      } catch (e) {
        if (!mounted) return;
        setState(() => _status = VpnStatus.started);
        _snack(context.tr('Error: {error}', {'error': '$e'}));
      }
    } else {
      if (_selectedConfig == null) {
        _snack(context.tr('Please select a config first'));
        return;
      }
      try {
        if (mounted) {
          setState(() => _status = VpnStatus.starting);
        }
        await _refreshRuntimeState();
        if (!mounted || _status != VpnStatus.starting) return;
        final runtimeMode = _mode;
        final engine = _coreEngine;
        if (runtimeMode == VpnMode.vpn) {
          final has = await widget.v2rayBox.checkVpnPermission();
          if (!has) {
            final granted = await widget.v2rayBox.requestVpnPermission();
            if (!mounted) return;
            if (!granted) {
              if (mounted) {
                setState(() => _status = VpnStatus.stopped);
              }
              _snack(context.tr('VPN permission required'));
              return;
            }
          }
        }
        if (!mounted || _status != VpnStatus.starting) return;
        final node = _selectedConfig!;
        final profile = _library.profiles[node.link]!;
        final custom = profile.edits['$engine/${runtimeMode.name}'];
        final err = custom == null
            ? await widget.v2rayBox.parseConfig(node.link)
            : await widget.v2rayBox.checkConfigJson(custom);
        if (!mounted || _status != VpnStatus.starting) return;
        if (err.isNotEmpty) {
          if (mounted) {
            setState(() => _status = VpnStatus.stopped);
          }
          _snack(context.tr('Config error: {error}', {'error': err}));
          return;
        }
        final ok = custom == null
            ? await widget.v2rayBox.connect(node.link, name: node.name)
            : await widget.v2rayBox.connectWithJson(
                custom,
                name: node.name,
                engine: engine,
              );
        if (!ok && mounted) {
          setState(() => _status = VpnStatus.stopped);
          _snack(context.tr('Failed to connect'));
        }
      } catch (e) {
        if (!mounted) return;
        setState(() => _status = VpnStatus.stopped);
        _snack(context.tr('Connection failed: {error}', {'error': '$e'}));
      }
    }
  }

  Future<void> _viewConfigJson(VpnConfig config) async {
    if (_importing || _writing) return;
    try {
      final engine = await widget.v2rayBox.resolveEngine(config.link);
      final mode = await widget.v2rayBox.getServiceMode();
      final scope = '$engine/${mode.name}';
      final saved = _library.profiles[config.link]?.edits[scope];
      final json = saved ?? await widget.v2rayBox.generateConfig(config.link);
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => ConfigEditorPage(
            v2rayBox: widget.v2rayBox,
            configJson: json,
            configName: config.name,
            engine: engine,
            mode: mode,
            saved: saved != null,
            onSave: (value) =>
                _commit(_library.edit(config.link, scope, value)),
            onConnect: (value) async {
              if (_status != VpnStatus.stopped) {
                _snack(context.tr('Disconnect before switching nodes.'));
                return false;
              }
              if (mode == VpnMode.vpn &&
                  !await widget.v2rayBox.checkVpnPermission() &&
                  !await widget.v2rayBox.requestVpnPermission()) {
                if (mounted) _snack(context.tr('VPN permission required'));
                return false;
              }
              if (!mounted) return false;
              _selectConfig(config);
              return widget.v2rayBox.connectWithJson(
                value,
                name: config.name,
                engine: engine,
              );
            },
          ),
        ),
      );
    } catch (e) {
      if (mounted) _snack(context.tr('Error: {error}', {'error': '$e'}));
    }
  }

  void _showQrCode(VpnConfig config) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(config.name, overflow: TextOverflow.ellipsis),
        content: SizedBox(
          width: 280,
          height: 280,
          child: Center(
            child: QrImageView(
              data: config.link,
              version: QrVersions.auto,
              size: 260,
              backgroundColor: Colors.white,
              eyeStyle: const QrEyeStyle(
                color: Colors.black,
                eyeShape: QrEyeShape.square,
              ),
              dataModuleStyle: const QrDataModuleStyle(
                color: Colors.black,
                dataModuleShape: QrDataModuleShape.square,
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(context.tr('Close')),
          ),
        ],
      ),
    );
  }

  void _shareConfig(VpnConfig config) {
    SharePlus.instance.share(ShareParams(text: config.link));
  }

  void _copyLink(VpnConfig config) {
    Clipboard.setData(ClipboardData(text: config.link));
    _snack(context.tr('Link copied'));
  }

  void _snack(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        behavior: SnackBarBehavior.floating,
        backgroundColor: const Color(0xFF2D2D44),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final query = _search.text.trim().toLowerCase();
    final nodes = _configs
        .where(
          (node) =>
              (_source == null ||
                  _library.profiles[node.link]!.sources.contains(_source)) &&
              (query.isEmpty ||
                  '${node.name} ${node.protocolDisplayName} ${node.server ?? ''}'
                      .toLowerCase()
                      .contains(query)),
        )
        .toList();
    if (_sortByPing) {
      int rank(VpnConfig node) => node.ping < 0 ? 1 << 31 : node.ping;
      nodes.sort((a, b) => rank(a).compareTo(rank(b)));
    }
    return SafeArea(
      child: Column(
        children: [
          _buildHeader(),
          if (_importing) const LinearProgressIndicator(),
          Expanded(
            child: CustomScrollView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              slivers: [
                SliverToBoxAdapter(
                  child: Column(
                    children: [
                      _buildConnectionCard(),
                      if (_mode == VpnMode.proxy) _buildProxyModeCard(),
                      _buildStatsRow(),
                      _buildTotalTrafficCard(),
                      _buildConfigSection(nodes.length),
                    ],
                  ),
                ),
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  sliver: SliverList.builder(
                    itemCount: nodes.length,
                    itemBuilder: (ctx, i) {
                      final config = nodes[i];
                      return _ConfigTile(
                        config: config,
                        edited:
                            _library.profiles[config.link]!.edits.isNotEmpty,
                        onTap: () => _selectConfig(config),
                        onPing: () => _pingConfig(config),
                        onDelete: () => _deleteConfig(config),
                        onViewJson: () => _viewConfigJson(config),
                        onShowQr: () => _showQrCode(config),
                        onShare: () => _shareConfig(config),
                        onCopyLink: () => _copyLink(config),
                      );
                    },
                  ),
                ),
                const SliverToBoxAdapter(child: SizedBox(height: 48)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader() {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    'PocketCore',
                    style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ),
                Text(
                  [
                    context.tr(
                      _mode == VpnMode.vpn ? 'VPN mode' : 'Local proxy mode',
                    ),
                    _coreEngine == 'singbox' ? 'sing-box' : 'Xray',
                    if (_library.profiles[_selectedConfig?.link]?.edits
                            .containsKey('$_coreEngine/${_mode.name}') ==
                        true)
                      context.tr('Saved JSON'),
                  ].join(' · '),
                  style: TextStyle(color: Colors.grey[400], fontSize: 14),
                ),
              ],
            ),
          ),
          Row(
            children: [
              IconButton(
                icon: const Icon(Icons.speed),
                onPressed: _configs.isEmpty || _pingAllInProgress
                    ? null
                    : _pingAll,
                tooltip: context.tr('Ping All'),
              ),
              PopupMenuButton<String>(
                enabled: !_importing && _loaded,
                icon: const Icon(Icons.add),
                tooltip: context.tr('Add subscription or node'),
                onSelected: (v) {
                  switch (v) {
                    case 'clipboard':
                      _addFromClipboard();
                    case 'qr':
                      _addFromQrScan();
                    case 'text':
                      _addFromTextInput();
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'clipboard',
                    child: ListTile(
                      leading: Icon(Icons.content_paste),
                      title: Text(context.tr('From Clipboard')),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'qr',
                    child: ListTile(
                      leading: Icon(Icons.qr_code_scanner),
                      title: Text(context.tr('Scan QR Code')),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'text',
                    child: ListTile(
                      leading: Icon(Icons.edit),
                      title: Text(context.tr('Enter Manually')),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildConnectionCard() {
    final isConnected = _status == VpnStatus.started;
    final isTransitioning =
        _status == VpnStatus.starting || _status == VpnStatus.stopping;

    String statusText = context.tr('Disconnected');
    Color statusColor = Colors.grey;
    IconData statusIcon = Icons.shield_outlined;

    if (isConnected) {
      statusText = context.tr('Connected');
      statusColor = const Color(0xFF00D9FF);
      statusIcon = Icons.shield;
    } else if (_status == VpnStatus.starting) {
      statusText = context.tr('Connecting...');
      statusColor = const Color(0xFFFFA502);
    } else if (_status == VpnStatus.stopping) {
      statusText = context.tr('Disconnecting...');
      statusColor = const Color(0xFFFFA502);
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: GestureDetector(
        onTap: _toggleConnection,
        child: Card(
          child: Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              gradient: isConnected
                  ? LinearGradient(
                      colors: [
                        const Color(0xFF6C5CE7).withValues(alpha: 0.3),
                        const Color(0xFF00D9FF).withValues(alpha: 0.1),
                      ],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    )
                  : null,
            ),
            child: Row(
              children: [
                AnimatedBuilder(
                  animation: _pulseAnim,
                  builder: (context, child) {
                    return Transform.scale(
                      scale: isTransitioning ? _pulseAnim.value : 1.0,
                      child: Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: statusColor.withValues(alpha: 0.2),
                        ),
                        child: isTransitioning
                            ? SizedBox(
                                width: 32,
                                height: 32,
                                child: CircularProgressIndicator(
                                  strokeWidth: 3,
                                  valueColor: AlwaysStoppedAnimation(
                                    statusColor,
                                  ),
                                ),
                              )
                            : Icon(statusIcon, color: statusColor, size: 32),
                      ),
                    );
                  },
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        statusText,
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                          color: statusColor,
                        ),
                      ),
                      if (_selectedConfig != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          _selectedConfig!.name,
                          style: TextStyle(
                            color: Colors.grey[400],
                            fontSize: 14,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ],
                  ),
                ),
                Icon(
                  isConnected
                      ? Icons.stop_circle_outlined
                      : Icons.play_circle_outline,
                  color: statusColor,
                  size: 40,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Color _proxyStatusColor(bool? ready, bool connected) {
    if (!connected) return Colors.grey;
    if (ready == null) return const Color(0xFFFFA502);
    return ready ? const Color(0xFF2ED573) : const Color(0xFFFF4757);
  }

  String _proxyStatusText(bool? ready, bool connected) {
    if (!connected) return context.tr('Connect first');
    if (ready == null) return context.tr('Not tested');
    return ready ? context.tr('Ready') : context.tr('Not listening');
  }

  Widget _buildProxyModeCard() {
    final endpoints = _proxyEndpointsForCurrentCore();
    final connected = _status == VpnStatus.started;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFA502).withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      Icons.settings_ethernet,
                      color: Color(0xFFFFA502),
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          context.tr('Proxy Mode Endpoints'),
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          context.tr('Core: {core}', {
                            'core': _coreEngine == 'singbox'
                                ? 'sing-box'
                                : 'xray',
                          }),
                          style: TextStyle(
                            color: Colors.grey[400],
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                context.tr(
                  'In Proxy mode, apps may not route traffic automatically. Set proxy manually in app/system settings using these local endpoints.',
                ),
                style: TextStyle(
                  color: Colors.grey[350],
                  fontSize: 12,
                  height: 1.3,
                ),
              ),
              const SizedBox(height: 10),
              ...endpoints.map((endpoint) {
                final ready = _proxyEndpointStatus[endpoint.uri];
                final statusColor = _proxyStatusColor(ready, connected);
                final statusText = _proxyStatusText(ready, connected);
                return Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.white10),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Text(
                                  endpoint.label,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 12,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    endpoint.note,
                                    style: TextStyle(
                                      color: Colors.grey[500],
                                      fontSize: 11,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              endpoint.uri,
                              style: TextStyle(
                                color: Colors.grey[300],
                                fontSize: 12,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  color: statusColor,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                statusText,
                                style: TextStyle(
                                  color: statusColor,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                          IconButton(
                            icon: const Icon(Icons.copy_rounded, size: 18),
                            tooltip: context.tr('Copy endpoint'),
                            onPressed: () => _copyProxyEndpoint(endpoint.uri),
                            color: const Color(0xFF00D9FF),
                            visualDensity: VisualDensity.compact,
                          ),
                        ],
                      ),
                    ],
                  ),
                );
              }),
              const SizedBox(height: 4),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: connected && !_proxyProbeInProgress
                        ? _probeLocalProxyEndpoints
                        : null,
                    icon: _proxyProbeInProgress
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.wifi_find, size: 16),
                    label: Text(
                      _proxyProbeInProgress
                          ? context.tr('Testing...')
                          : context.tr('Test Local Proxy'),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _refreshRuntimeState,
                    icon: const Icon(Icons.sync, size: 16),
                    label: Text(context.tr('Refresh')),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStatsRow() {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          Expanded(
            child: _StatTile(
              icon: Icons.arrow_upward,
              label: context.tr('Upload'),
              value: _stats.formattedUplink,
              total: _stats.formattedUplinkTotal,
              color: const Color(0xFF6C5CE7),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: _StatTile(
              icon: Icons.arrow_downward,
              label: context.tr('Download'),
              value: _stats.formattedDownlink,
              total: _stats.formattedDownlinkTotal,
              color: const Color(0xFF00D9FF),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTotalTrafficCard() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFF2ED573).withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.data_usage,
                  color: Color(0xFF2ED573),
                  size: 24,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.tr('Total Traffic'),
                      style: TextStyle(color: Colors.grey[400], fontSize: 12),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _totalTraffic.formattedTotal,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF2ED573),
                      ),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.arrow_upward,
                        size: 12,
                        color: Color(0xFF6C5CE7),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        _totalTraffic.formattedUpload,
                        style: TextStyle(color: Colors.grey[400], fontSize: 11),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.arrow_downward,
                        size: 12,
                        color: Color(0xFF00D9FF),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        _totalTraffic.formattedDownload,
                        style: TextStyle(color: Colors.grey[400], fontSize: 11),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(width: 8),
              IconButton(
                icon: const Icon(Icons.refresh, color: Colors.grey),
                onPressed: () async {
                  await widget.v2rayBox.resetTotalTraffic();
                  await _loadTraffic();
                  if (!mounted) return;
                  _snack(context.tr('Total traffic reset'));
                },
                tooltip: context.tr('Reset'),
                iconSize: 20,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildConfigSection(int visible) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_library.subscriptions.isNotEmpty) ...[
            Text(
              context.tr('Subscriptions'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            for (final entry in _library.subscriptions.entries)
              Card(
                child: ListTile(
                  contentPadding: const EdgeInsets.only(left: 14, right: 4),
                  selectedColor: const Color(0xFF00D9FF),
                  selected: _source == entry.key,
                  onTap: () => setState(
                    () => _source = _source == entry.key ? null : entry.key,
                  ),
                  title: Text(
                    entry.value.name,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    '${context.tr('{count} items', {'count': '${_library.count(entry.key)}'})} · ${entry.value.updated.toLocal().toString().substring(0, 16)}',
                    style: const TextStyle(fontSize: 11),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: context.tr('Update subscription'),
                        icon: const Icon(Icons.sync),
                        onPressed: _importing
                            ? null
                            : () => _importText(entry.value.url),
                      ),
                      IconButton(
                        tooltip: context.tr('Delete'),
                        icon: const Icon(Icons.delete_outline),
                        onPressed: _importing
                            ? null
                            : () => _removeSubscription(entry.key),
                      ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 10),
          ],
          Row(
            children: [
              Expanded(
                child: Text(
                  '${context.tr('Nodes')}  $visible / ${_configs.length}',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              if (_source != null)
                TextButton(
                  onPressed: () => setState(() => _source = null),
                  child: Text(context.tr('Show all')),
                ),
              IconButton(
                icon: const Icon(Icons.sort),
                tooltip: context.tr('Sort by latency'),
                isSelected: _sortByPing,
                selectedIcon: const Icon(Icons.sort, color: Color(0xFF00D9FF)),
                onPressed: () => setState(() => _sortByPing = !_sortByPing),
              ),
            ],
          ),
          if (_configs.isNotEmpty) ...[
            TextField(
              controller: _search,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: context.tr('Name, server or protocol'),
                isDense: true,
                prefixIcon: const Icon(Icons.search),
                border: const OutlineInputBorder(),
                suffixIcon: _search.text.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => setState(_search.clear),
                      ),
              ),
            ),
            if (visible == 0)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(context.tr('No matching nodes')),
              ),
          ] else ...[
            Text(context.tr('No configs added'), textAlign: TextAlign.center),
            TextButton.icon(
              onPressed: _addFromClipboard,
              icon: const Icon(Icons.content_paste),
              label: Text(context.tr('From Clipboard')),
            ),
          ],
        ],
      ),
    );
  }
}

class _LocalProxyEndpoint {
  final String label;
  final String uri;
  final String note;

  const _LocalProxyEndpoint({
    required this.label,
    required this.uri,
    required this.note,
  });
}

class _StatTile extends StatelessWidget {
  final IconData icon;
  final String label, value, total;
  final Color color;

  const _StatTile({
    required this.icon,
    required this.label,
    required this.value,
    required this.total,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: color, size: 18),
                const SizedBox(width: 8),
                Text(
                  label,
                  style: TextStyle(color: Colors.grey[400], fontSize: 12),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              value,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: color,
              ),
            ),
            Text(
              context.tr('Total: {total}', {'total': total}),
              style: TextStyle(color: Colors.grey[500], fontSize: 11),
            ),
          ],
        ),
      ),
    );
  }
}

class _ConfigTile extends StatelessWidget {
  final VpnConfig config;
  final bool edited;
  final VoidCallback onTap,
      onPing,
      onDelete,
      onViewJson,
      onShowQr,
      onShare,
      onCopyLink;

  const _ConfigTile({
    required this.config,
    required this.edited,
    required this.onTap,
    required this.onPing,
    required this.onDelete,
    required this.onViewJson,
    required this.onShowQr,
    required this.onShare,
    required this.onCopyLink,
  });

  @override
  Widget build(BuildContext context) {
    final isPinging = config.ping == -2;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: config.isSelected
                ? Border.all(color: const Color(0xFF6C5CE7), width: 2)
                : null,
          ),
          child: Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: _protocolColor(config.protocol).withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Center(
                  child: Text(
                    config.protocol.substring(0, 1).toUpperCase(),
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                      color: _protocolColor(config.protocol),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      config.name,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 15,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      config.protocolDisplayName + (edited ? ' · JSON' : ''),
                      style: TextStyle(color: Colors.grey[400], fontSize: 12),
                    ),
                  ],
                ),
              ),
              if (isPinging)
                const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: _pingColor(config.ping).withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    config.pingDisplay == 'Timeout'
                        ? context.tr('Timeout')
                        : config.pingDisplay,
                    style: TextStyle(
                      color: _pingColor(config.ping),
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              const SizedBox(width: 4),
              PopupMenuButton<String>(
                icon: Icon(Icons.more_vert, color: Colors.grey[400]),
                onSelected: (v) {
                  switch (v) {
                    case 'ping':
                      onPing();
                    case 'json':
                      onViewJson();
                    case 'qr':
                      onShowQr();
                    case 'share':
                      onShare();
                    case 'copy':
                      onCopyLink();
                    case 'delete':
                      onDelete();
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'ping',
                    child: ListTile(
                      leading: Icon(Icons.speed),
                      title: Text(context.tr('Ping')),
                      dense: true,
                    ),
                  ),
                  PopupMenuItem(
                    value: 'json',
                    child: ListTile(
                      leading: Icon(Icons.code),
                      title: Text(context.tr('View / Edit JSON')),
                      dense: true,
                    ),
                  ),
                  PopupMenuItem(
                    value: 'qr',
                    child: ListTile(
                      leading: Icon(Icons.qr_code),
                      title: Text(context.tr('Show QR Code')),
                      dense: true,
                    ),
                  ),
                  PopupMenuItem(
                    value: 'share',
                    child: ListTile(
                      leading: Icon(Icons.share),
                      title: Text(context.tr('Share')),
                      dense: true,
                    ),
                  ),
                  PopupMenuItem(
                    value: 'copy',
                    child: ListTile(
                      leading: Icon(Icons.copy),
                      title: Text(context.tr('Copy Link')),
                      dense: true,
                    ),
                  ),
                  PopupMenuItem(
                    value: 'delete',
                    child: ListTile(
                      leading: Icon(Icons.delete, color: Colors.red),
                      title: Text(
                        context.tr('Delete'),
                        style: TextStyle(color: Colors.red),
                      ),
                      dense: true,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Color _protocolColor(String p) {
    switch (p.toLowerCase()) {
      case 'vmess':
        return const Color(0xFF6C5CE7);
      case 'vless':
        return const Color(0xFF00D9FF);
      case 'trojan':
        return const Color(0xFFFFA502);
      case 'ss':
        return const Color(0xFF2ED573);
      case 'hysteria2':
      case 'hy2':
      case 'hysteria':
      case 'hy':
        return const Color(0xFFE84393);
      case 'tuic':
        return const Color(0xFFFD79A8);
      case 'wireguard':
      case 'wg':
        return const Color(0xFF00B894);
      case 'ssh':
        return const Color(0xFF74B9FF);
      default:
        return Colors.grey;
    }
  }

  Color _pingColor(int ping) {
    if (ping < 0) return Colors.grey;
    if (ping < 100) return const Color(0xFF2ED573);
    if (ping < 300) return const Color(0xFFFFA502);
    return const Color(0xFFE74C3C);
  }
}

class QrScannerPage extends StatefulWidget {
  const QrScannerPage({super.key});

  @override
  State<QrScannerPage> createState() => _QrScannerPageState();
}

class _QrScannerPageState extends State<QrScannerPage> {
  final MobileScannerController _controller = MobileScannerController();
  bool _scanned = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(context.tr('Scan QR Code')),
        backgroundColor: Colors.transparent,
      ),
      body: MobileScanner(
        controller: _controller,
        onDetect: (capture) {
          if (_scanned) return;
          final barcode = capture.barcodes.firstOrNull;
          if (barcode?.rawValue != null) {
            _scanned = true;
            Navigator.pop(context, barcode!.rawValue);
          }
        },
      ),
    );
  }
}
