import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_state.dart';
import 'design.dart';
import 'models.dart';
import 'node_details.dart';
import 'pages/run_page.dart' show visibleTracks;
import 'rule_details.dart';
import 'settings_details.dart';
import 'shell_style.dart';
import 'traffic_details.dart';
import 'theme.dart';
import 'update_ui.dart';
import 'widgets.dart';

export 'shell_style.dart';

// Stable, session-local row keys. Snapshots never prefill passwords,
// subscription URLs or full links. Copy-to-clipboard is performed here.
class ShellSnapshot {
  final _ids = Expando<int>();
  int _serial = 0;
  int id(NodeConfig n) => _ids[n] ??= ++_serial;

  // Range returns the entire day ledger even for a short span. Mirror the
  // core's trailing-day selection and use actual dates (gaps are possible).
  static List<List<Object>> trafficBars(TrafficSnapshot t, int span) {
    if (span == 1) {
      return [
        for (final h in t.hours)
          [
            '${h.hour.toString().padLeft(2, '0')}:00',
            h.total,
            h.directUp + h.directDown,
          ],
      ];
    }
    return [
      for (final d in t.days.skip(
        t.days.length > span ? t.days.length - span : 0,
      ))
        [
          d.day.length == 10 ? d.day.substring(5) : d.day,
          d.total,
          d.directTotal,
        ],
    ];
  }

  Map<String, Object?> read(AppState s) {
    final t = s.traffic;
    final stats = s.stats;
    final node = s.activeNode;
    final d = s.uptime;
    String pad(int value) => value.toString().padLeft(2, '0');
    return {
      'style': ShellStyle.current.value,
      'styles': ShellStyle.choices,
      'styleOrder': ShellStyle.choices.keys.toList(),
      'theme': s.themeMode,
      'palette': s.palette,
      'paletteNames': {for (final p in yamabikoPalettes) p.id: p.name},
      'paletteOrder': [for (final p in yamabikoPalettes) p.id],
      'palettes': {for (final p in yamabikoPalettes) p.id: p.accent.toARGB32()},
      ...Design.instance.tokens.toJson(),
      'glass': ShellStyle.liquidGlass,
      'conn': s.conn.name,
      'waitingForExit': s.waitingForExit,
      'error': s.lastError,
      'switching': s.switchingTo,
      'uptime':
          '${pad(d.inHours)}:${pad(d.inMinutes % 60)}:${pad(d.inSeconds % 60)}',
      'node': node?.name ?? '',
      'server': node?.server ?? '',
      'tags': node?.featureTags.join(' · ') ?? '',
      'active': node == null ? -1 : id(node),
      'nodes': [
        for (final n in s.nodes)
          {
            'id': id(n),
            'name': n.name,
            'server': n.server,
            'transport': n.transport.toUpperCase(),
            'ms': s.latency[n.server],
          },
      ],
      'split': s.split.name,
      'battery': s.batterySaver,
      'lookup': s.ipLookup,
      'apps': s.perAppMode == 'off' ? '已关闭' : '${s.perApp.length} 个应用',
      'rules': '${s.nameRules.length} 条规则 · ${s.lanes.length} 个通道',
      'subscription': s.subUpdated,
      'update': updateLine(s),
      'available': s.updateAvailable != null,
      'version': kAppVersion,
      'core': s.version,
      'down': formatRate(s.downKbps),
      'up': formatRate(s.upKbps),
      'received': formatBytes(s.totalBytesDown),
      'sent': formatBytes(s.totalBytesUp),
      'history': [
        for (final p in s.speedHistory) [p.downKbps, p.upKbps],
      ],
      'rtt': stats == null ? '—' : '${stats.rttMs.round()} ms',
      'loss': stats == null ? '—' : '${stats.lossPct.toStringAsFixed(2)}%',
      'channel': stats == null
          ? '等待采样'
          : [
              stats.transportChannel,
              if (stats.maxWire > 0) 'PMTU ${stats.maxWire} B',
            ].join(' · '),
      'minRtt': stats == null ? '—' : '${stats.minRttMs.round()} ms',
      'bandwidth': stats == null
          ? '—'
          : '${stats.btlBwMbps.toStringAsFixed(1)} Mbps',
      'delivered': formatCount(s.totalDelivered),
      'recovered': formatCount(s.totalRecovered),
      'tracks': [
        for (final path in visibleTracks(
          s.paths,
          s.batterySaver ? 1 : node?.paths ?? 1,
        ))
          {
            'id': path.id,
            'state': path.dead
                ? '失效'
                : path.active
                ? '活跃'
                : '待命',
            'rtt': path.rttMs > 0 ? '${path.rttMs} ms' : '—',
            'loss': path.loss == null
                ? '—'
                : '${(path.loss! * 100).toStringAsFixed(1)}%',
          },
      ],
      'speed': s.speedTesting
          ? '测速中…'
          : s.speedError.isNotEmpty
          ? s.speedError
          : s.speedMbps == null
          ? '隧道测速 · 10 MiB'
          : '${s.speedMbps!.toStringAsFixed(1)} Mbps · ${s.speedTtfbMs} ms',
      'testing': s.speedTesting,
      'days': s.trafficRangeDays,
      if (t != null) ...{
        'total': formatBytes(t.total),
        'direct': formatBytes(t.directTotal),
        'proxy': formatBytes(t.proxyTotal),
        'hosts': t.hosts.length,
        'trafficApps': t.apps.length,
        'rangeUp': formatBytes(t.up),
        'rangeDown': formatBytes(t.down),
        'proxyShare': t.total == 0 ? 0 : (100 * t.proxyTotal / t.total).round(),
        'bars': trafficBars(t, s.trafficRangeDays),
      },
    };
  }
}

class ComposeShell extends StatefulWidget {
  final Widget classic;
  const ComposeShell({super.key, required this.classic});
  @override
  State<ComposeShell> createState() => _ComposeShellState();
}

class _ComposeShellState extends State<ComposeShell> {
  final s = AppState.instance;
  final data = ShellSnapshot();
  static const bridge = ShellStyle.channel;
  final nodes = NodeDetailsBridge();
  final traffic = TrafficDetailsBridge();
  final settings = SettingsDetailsBridge();
  final rules = RuleDetailsBridge();
  final _stack = <String>[];
  String get route => _stack.isEmpty ? '' : _stack.last;
  int _navigation = 0;
  int? _editId;
  int? get _editIndex => _editId == null ? null : _index(_editId);
  int _index(Object? key) => s.nodes.indexWhere((n) => data.id(n) == key);

  static const _pages = {
    'import': 'node',
    'sub': 'node',
    'add': 'node',
    'edit': 'node',
    'trafficApps': 'traffic',
    'candidates': 'traffic',
    'hours': 'traffic',
    'savings': 'traffic',
    'hosts': 'traffic',
    'logs': 'settings',
    'apps': 'settings',
    'rules': 'rule',
    'sets': 'rule',
    'entries': 'rule',
    'update': 'update',
  };

  Map<String, Object?> _detail() => switch (_pages[route]) {
    'node' => nodes.read(s, route, _editIndex),
    'traffic' => traffic.read(s, route),
    'settings' => settings.read(s, route),
    'rule' => rules.read(s, route),
    'update' => {
      'phase': s.updatePhase,
      'progress': s.updateTotal == 0
          ? 0.0
          : (s.updateGot / s.updateTotal).clamp(0.0, 1.0),
      'notes': s.updateAvailable?.notes ?? '',
      'updateError': s.updateError,
    },
    _ => const {},
  };

  bool get classic => ShellStyle.current.value == 'classic';

  @override
  void initState() {
    super.initState();
    bridge.setMethodCallHandler(_handle);
    ShellStyle.current.addListener(_styleChanged);
    s.addListener(_render);
    Design.instance.addListener(_render);
    WidgetsBinding.instance.addPostFrameCallback((_) => _render());
  }

  @override
  void dispose() {
    if (route == 'rules') s.watchFlows = false;
    s.removeListener(_render);
    Design.instance.removeListener(_render);
    ShellStyle.current.removeListener(_styleChanged);
    bridge.setMethodCallHandler(null);
    if (ShellStyle.sdk > 0) unawaited(bridge.invokeMethod<void>('dispose'));
    super.dispose();
  }

  void _styleChanged() {
    setState(() {});
    if (classic) {
      if (route == 'rules') s.watchFlows = false;
      _stack.clear();
      _editId = null;
      _navigation++;
      if (ShellStyle.sdk > 0) unawaited(bridge.invokeMethod<void>('dispose'));
    } else {
      _render();
    }
  }

  void _render() {
    if (!mounted || classic) return;
    unawaited(_publish());
  }

  Future<void> _publish() async {
    try {
      await bridge.invokeMethod<void>('render', {
        ...data.read(s),
        'route': route,
        ..._detail(),
      });
    } on MissingPluginException {
      if (mounted) _fallback();
    } on PlatformException {
      if (mounted) _fallback();
    }
  }

  void _fallback() {
    // A missing native host must never leave a blank home screen. Keep the
    // saved choice intact for the next launch with a working host.
    ShellStyle.sdk = 0;
    ShellStyle.current.value = 'classic';
  }

  // Flutter owns the system back gesture, but Compose stays mounted while
  // navigating. No blank Flutter route or second Material theme is needed.
  void _open(String page, {int? editId}) {
    if (!_pages.containsKey(page) || _stack.contains(page)) return;
    if (route == 'rules') s.watchFlows = false;
    _editId = editId;
    setState(() {
      _stack.add(page);
      _navigation++;
    });
    _render();
  }

  void _back() {
    if (_stack.isEmpty) return;
    if (route == 'rules') s.watchFlows = false;
    _editId = null;
    setState(() {
      _stack.removeLast();
      _navigation++;
    });
    _render();
  }

  Future<void> _notice(String text) =>
      bridge.invokeMethod<void>('notice', text);

  Future<void> _dispatch(String action, dynamic arg) async {
    final owner = _pages[route];
    if (owner == null || !action.startsWith('$owner.')) return;
    // An effect from a disposed tab can race navigation to another rule page.
    if (action == 'rule.watch' && route != 'rules') return;
    final before = _navigation;
    String? message;
    try {
      message = switch (owner) {
        'node' => await nodes.handle(s, action, arg, _editIndex),
        'settings' => await settings.handle(s, action, arg),
        'traffic' => await traffic.handle(s, action, arg),
        'rule' => await rules.handle(s, action, arg),
        _ => null,
      };
    } catch (_) {
      // A pasted link or service error may contain credentials.
      message = '操作失败，请检查输入或连接后重试';
    }
    if (!mounted || classic) return;
    // A delayed completion must never pop a newer page.
    if (_navigation == before) {
      if (message == 'back') {
        _back();
        return;
      }
      if (message == 'entries') {
        _open('entries');
        return;
      }
      if (message != null) await _notice(message);
    }
    _render();
  }

  Future<void> _handle(MethodCall call) async {
    if (!mounted || classic) return;
    final arg = call.arguments;
    if (call.method.contains('.')) return _dispatch(call.method, arg);
    switch (call.method) {
      case 'back':
        _back();
      case 'liquidGlass':
        await ShellStyle.setLiquidGlass(arg as bool);
        _render();
      case 'style':
        await ShellStyle.select(arg as String);
      case 'design':
        final change = Map<String, dynamic>.from(arg as Map);
        final design = Design.instance;
        if (change.isEmpty) {
          await design.reset();
        } else {
          await design.set(
            DesignTokens.fromJson({...design.tokens.toJson(), ...change}),
          );
        }
      case 'theme':
        s.setThemeMode(arg as String);
      case 'palette':
        s.setPalette(arg as String);
      case 'toggle':
        if (s.isBusy) return;
        if (s.isConnected) {
          await s.stop();
        } else if (s.activeNode != null) {
          await s.start();
        }
      case 'split':
        s.setSplit(SplitMode.values.byName(arg as String));
      case 'battery':
        s.setBatterySaver(arg as bool);
      case 'lookup':
        s.setIpLookup(arg as bool);
      case 'days':
        s.setTrafficRangeDays(arg as int);
      case 'probe':
        await s.probeLatencies();
      case 'speed':
        if (s.isConnected) await s.runSpeedTest();
      case 'select':
        if (!s.isBusy) s.setActive(_index(arg));
      case 'move':
        final pair = arg as List;
        await s.moveNode(_index(pair.first), _index(pair.last));
      case 'remove':
        final i = _index(arg);
        if (i >= 0 && !(i == s.activeIndex && (s.isConnected || s.isBusy))) {
          await s.removeNode(i);
        }
      case 'copy':
        final i = _index(arg);
        if (i >= 0)
          await Clipboard.setData(ClipboardData(text: s.nodes[i].toLink()));
      case 'edit':
        if (_index(arg) >= 0) _open('edit', editId: arg as int);
      case 'page':
        _open(arg as String);
      case 'update':
        if (s.updateChecking) return;
        final before = _navigation;
        if (s.updateAvailable == null) await s.checkUpdate(manual: true);
        if (!mounted || classic || _navigation != before) return;
        if (s.updateAvailable == null) {
          await _notice(s.updateError.isEmpty ? '已是最新版本' : s.updateError);
        } else {
          _open('update');
        }
      case 'download':
        if (route != 'update' || s.updatePhase == 'downloading') return;
        if (s.updatePhase != 'ready') {
          try {
            await s.downloadUpdate(preferProxy: arg == 'proxy');
          } catch (_) {
            // AppState publishes the error and resets the button for a retry.
          }
        } else {
          try {
            if (!await s.installUpdate())
              await _notice('请在系统设置中允许安装未知应用，再次点击安装');
          } catch (_) {
            await _notice('安装失败，请重试');
          }
        }
    }
  }

  @override
  Widget build(BuildContext context) => classic
      ? widget.classic
      : PopScope<Object?>(
          canPop: _stack.isEmpty,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) _back();
          },
          child: const Scaffold(),
        );
}
