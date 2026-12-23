import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_state.dart';
import 'design.dart';
import 'models.dart';
import 'pages/import_page.dart';
import 'pages/logs_page.dart';
import 'pages/node_edit_page.dart';
import 'pages/per_app_page.dart';
import 'pages/run_page.dart' show visibleTracks;
import 'pages/split_page.dart';
import 'pages/subscription_page.dart';
import 'pages/traffic_page.dart';
import 'shell_style.dart';
import 'theme.dart';
import 'update_ui.dart';
import 'widgets.dart';

export 'shell_style.dart';

// Stable, session-local row keys. Passwords, subscription URLs and full
// tsubasa links stay in Dart; even copy-to-clipboard is performed here.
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
      'conn': s.conn.name,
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
              s.wireTransport == 'tcp' ? 'TCP/TLS' : stats.transportChannel,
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
  bool detail = false;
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
      if (ShellStyle.sdk > 0) unawaited(bridge.invokeMethod<void>('dispose'));
    } else {
      _render();
    }
  }

  void _render() {
    if (!mounted || classic || detail) return;
    unawaited(_publish());
  }

  Future<void> _publish() async {
    try {
      await bridge.invokeMethod<void>('render', data.read(s));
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

  Future<void> _open(Widget page) async {
    detail = true;
    try {
      await bridge.invokeMethod<void>('hide');
      if (!mounted) return;
      // The native view is hidden while Flutter owns this route. Avoid
      // animating against a blank Flutter home during either transition.
      await Navigator.of(context).push(
        PageRouteBuilder<void>(
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (_, _, _) => page,
        ),
      );
    } finally {
      detail = false;
      _render();
    }
  }

  Future<void> _handle(MethodCall call) async {
    if (!mounted || classic || detail) return;
    final arg = call.arguments;
    int index(Object? key) => s.nodes.indexWhere((n) => data.id(n) == key);
    switch (call.method) {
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
        if (!s.isBusy) s.setActive(index(arg));
      case 'move':
        final pair = arg as List;
        await s.moveNode(index(pair.first), index(pair.last));
      case 'remove':
        final i = index(arg);
        if (i >= 0 && !(i == s.activeIndex && (s.isConnected || s.isBusy))) {
          await s.removeNode(i);
        }
      case 'copy':
        final i = index(arg);
        if (i >= 0)
          await Clipboard.setData(ClipboardData(text: s.nodes[i].toLink()));
      case 'edit':
        final i = index(arg);
        if (i >= 0) await _open(NodeEditPage(index: i, existing: s.nodes[i]));
      case 'update':
        if (s.updateChecking) return;
        if (s.updateAvailable == null) {
          await s.checkUpdate(manual: true);
          if (mounted &&
              !detail &&
              !classic &&
              s.updateAvailable == null &&
              s.updateError.isEmpty) {
            await bridge.invokeMethod<void>('notice', '已是最新版本');
          }
        }
        if (!mounted || detail || classic || s.updateAvailable == null) return;
        detail = true;
        try {
          await bridge.invokeMethod<void>('hide');
          if (mounted) await onUpdateTap(context);
        } finally {
          detail = false;
          _render();
        }
      case 'page':
        final page = switch (arg) {
          'add' => const NodeEditPage(),
          'import' => const ImportNodePage(),
          'sub' => const SubscriptionPage(),
          'logs' => const LogsPage(),
          'rules' => const SplitPage(),
          'apps' => const PerAppPage(),
          'hosts' => const TrafficHostsPage(),
          'trafficApps' => const TrafficAppsPage(),
          'hours' => const TrafficHoursPage(),
          'candidates' => const TrafficCandidatesPage(),
          'savings' => const TrafficSavingsPage(),
          _ => null,
        };
        if (page != null) await _open(page);
    }
  }

  @override
  Widget build(BuildContext context) =>
      classic ? widget.classic : const Scaffold();
}
