import 'dart:async';

import 'package:collection/collection.dart';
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

// Order matches the native tab bar. Details replace the tab content.
enum ShellTab { dashboard, traffic, nodes, settings }

const _pages = {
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

// Stable, session-local row keys. Snapshots never prefill passwords,
// subscription URLs or full links. Copy-to-clipboard is performed here.
class ShellSnapshot {
  static final _palettes = {
    for (final p in yamabikoPalettes) p.id: p.accent.toARGB32(),
  };
  static final _paletteNames = {for (final p in yamabikoPalettes) p.id: p.name};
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

  // NodeConfig is immutable. Keeping probe results out of these rows also
  // keeps Compose's search and drag state independent of the probes.
  final _rows = Expando<Map<String, Object>>();
  Map<String, Object> _row(NodeConfig n) => _rows[n] ??= {
    'id': id(n),
    'name': n.name,
    'server': n.server,
    'transport': n.transport.toUpperCase(),
  };

  // Send the tab and its content together. A traffic tick should not build
  // the node list, and a dashboard tick should not redraw open forms.
  Map<String, Object?> read(
    AppState s, {
    required ShellTab tab,
    String route = '',
  }) {
    final root = route.isEmpty;
    final node = s.activeNode;
    return {
      'route': route,
      'tab': tab.index,
      'style': ShellStyle.current.value,
      'theme': s.themeMode,
      'palette': s.palette,
      'palettes': _palettes,
      ...Design.instance.tokens.toJson(),
      'glass': ShellStyle.liquidGlass,
      'conn': s.conn.name,
      if (root && (tab == ShellTab.dashboard || tab == ShellTab.nodes))
        'active': node == null ? -1 : id(node),
      if (root && tab == ShellTab.nodes) ...{
        'nodes': [for (final n in s.nodes) _row(n)],
        'latencies': <int, int>{
          for (final n in s.nodes)
            if (s.latency[n.server] case final int ms) id(n): ms,
        },
      },
      if (route == 'rules')
        'nodes': [
          for (final n in s.nodes) {'name': n.name, 'server': n.server},
        ],
      if (route == 'update' ||
          (root && (tab == ShellTab.dashboard || tab == ShellTab.settings)))
        'update': updateLine(s),
      if (root && tab == ShellTab.dashboard) ..._dashboard(s),
      if (root && tab == ShellTab.settings) ...{
        'styles': ShellStyle.choices,
        'styleOrder': ShellStyle.choices.keys.toList(),
        'paletteNames': _paletteNames,
        'paletteOrder': [for (final p in yamabikoPalettes) p.id],
        'battery': s.batterySaver,
        'lookup': s.ipLookup,
        'apps': s.perAppMode == 'off' ? '已关闭' : '${s.perApp.length} 个应用',
        'rules': '${s.nameRules.length} 条规则 · ${s.lanes.length} 个通道',
        'subscription': s.subUpdated,
        'version': kAppVersion,
        'core': s.version,
      },
      if ((root && tab == ShellTab.traffic) || _pages[route] == 'traffic')
        ..._traffic(s, route),
    };
  }

  Map<String, Object?> _dashboard(AppState s) {
    final stats = s.stats;
    final node = s.activeNode;
    final d = s.uptime;
    String pad(int value) => value.toString().padLeft(2, '0');
    return {
      'available': s.updateAvailable != null,
      'split': s.split.name,
      'waitingForExit': s.waitingForExit,
      'error': s.lastError,
      'switching': s.switchingTo,
      'uptime':
          '${pad(d.inHours)}:${pad(d.inMinutes % 60)}:${pad(d.inSeconds % 60)}',
      'node': node?.name ?? '',
      'server': node?.server ?? '',
      'tags': node?.featureTags.join(' · ') ?? '',
      'down': formatRate(s.downKbps),
      'up': formatRate(s.upKbps),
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
    };
  }

  Map<String, Object?> _traffic(AppState s, String route) {
    final t = s.traffic;
    // Detail pages display the ledger, not the live session counters.
    if (route.isNotEmpty) {
      if (t == null) return const {};
      return {
        'total': formatBytes(t.total),
        if (route == 'savings') 'direct': formatBytes(t.directTotal),
        if (route == 'hours') ...{
          'days': s.trafficRangeDays,
          if (s.trafficRangeDays == 1) 'bars': trafficBars(t, 1),
        },
      };
    }
    return {
      'received': formatBytes(s.totalBytesDown),
      'sent': formatBytes(s.totalBytesUp),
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

// StandardMessageCodec carries nested maps/lists. Compare by value, including
// newly built lists, and explicitly clear optional fields that disappeared.
// Navigation always replaces the panel, so old detail data is released.
class ShellUpdates {
  Map<String, Object?>? _last;

  void reset() => _last = null;

  ({String method, Map<String, Object?> fields})? next(
    Map<String, Object?> panel,
  ) {
    final last = _last;
    _last = panel;
    if (last == null ||
        last['route'] != panel['route'] ||
        last['tab'] != panel['tab']) {
      return (method: 'render', fields: panel);
    }
    final diff = _changes(last, panel);
    // Probe results arrive independently. Only this map is patched by ID;
    // the other nested fields are replaced as a unit (see Panel.patch).
    if (diff['latencies'] case final Map<int, int> current) {
      diff['latencies'] = _changes(last['latencies'] as Map<int, int>, current);
    }
    return diff.isEmpty ? null : (method: 'patch', fields: diff);
  }

  Map<K, Object?> _changes<K>(Map<K, Object?> last, Map<K, Object?> next) {
    const equality = DeepCollectionEquality();
    return {
      for (final e in next.entries)
        if (!equality.equals(last[e.key], e.value)) e.key: e.value,
      for (final key in last.keys)
        if (!next.containsKey(key)) key: null,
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
  final _updates = ShellUpdates();
  ShellTab _tab = ShellTab.dashboard;
  bool _scheduled = false;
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
    _render();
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
      _updates.reset();
      _tab = ShellTab.dashboard;
      _stack.clear();
      _editId = null;
      _navigation++;
      if (ShellStyle.sdk > 0) unawaited(bridge.invokeMethod<void>('dispose'));
    } else {
      _render();
    }
  }

  void _render() {
    if (!mounted || classic || _scheduled) return;
    _scheduled = true;
    // A burst of probe results, state notifications and the action reply
    // share one frame. Read state here, not when the first event arrived.
    WidgetsBinding.instance.scheduleFrameCallback((_) {
      _scheduled = false;
      if (mounted && !classic) unawaited(_publish());
    });
  }

  Future<void> _publish() async {
    final update = _updates.next({
      ...data.read(s, tab: _tab, route: route),
      ..._detail(),
    });
    if (update == null) return;
    try {
      // MethodChannel is FIFO. A recreated Android view can ask for a new
      // baseline rather than showing an incomplete patch as a full panel.
      final applied = await bridge.invokeMethod<bool>(
        update.method,
        update.fields,
      );
      if (applied == false && mounted && !classic) {
        _updates.reset();
        _render();
      }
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
      case 'sync':
        // An existing Flutter engine was attached to a fresh Activity.
        _updates.reset();
        _render();
      case 'tab':
        if (route.isNotEmpty ||
            arg is! int ||
            arg < 0 ||
            arg >= ShellTab.values.length) {
          return;
        }
        if (_tab.index == arg) return;
        _navigation++;
        _tab = ShellTab.values[arg];
        _render();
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
        if (i >= 0) {
          await Clipboard.setData(ClipboardData(text: s.nodes[i].toLink()));
        }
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
            if (!await s.installUpdate()) {
              await _notice('请在系统设置中允许安装未知应用，再次点击安装');
            }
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
