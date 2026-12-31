// Yamabiko Android client — application state.
//
// One ChangeNotifier the whole UI listens to. It owns the node list (persisted
// with shared_preferences), the connection lifecycle (the VPN service starts
// the Go core in its adapter mode through the yamabiko_core plugin), the
// chnRoute rule book, and a poller that asks the running tunnel's in-process
// control plane (/status) for the stats that drive the run page's figures.

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yamabiko_core/yamabiko_core.dart';

import 'config.dart';
import 'custom_rule_sets.dart';
import 'models.dart';
import 'rules_pack.dart';
import 'subscription.dart';
import 'theme.dart';
import 'update.dart';

/// One sample of the throughput curve the run page draws.
class SpeedPoint {
  final double t; // seconds since epoch
  final double downKbps;
  final double upKbps;
  const SpeedPoint(this.t, this.downKbps, this.upKbps);
}

/// One sample of the anti-loss counters, kept for the 60-second window.
class LossSample {
  final DateTime at;
  final int recovered;
  final int delivered;
  const LossSample(this.at, this.recovered, this.delivered);
}

enum ConnState { stopped, starting, connected, error }

enum _Pref {
  nodes,
  active,
  split,
  theme,
  palette,
  ipLookup,
  batterySaver,
  perAppMode,
  perApp,
  nameRules,
  lanes,
  subscription,
}

class AppState extends ChangeNotifier {
  AppState._();
  static final AppState instance = AppState._();

  // ---- persisted user state ----
  List<NodeConfig> nodes = [];
  int activeIndex = 0;
  // Keep one address per installation across reconnects, subscription refreshes
  // and Quick Settings starts. This is not a credential.
  int _addressSeed = Random.secure().nextInt(1 << 31);
  SplitMode split = SplitMode.rule;
  String themeMode = 'auto'; // auto | light | dark
  String palette = 'nozomi';
  bool ipLookup = true; // name the network behind addresses without a DNS name
  /// 省电模式是可选开关（默认关）：打开后会强制单路径/关 FEC/不跳端口并停
  /// 归属查询，会降速，所以正常默认保持满血。后台只停界面轮询，不停端口跳跃
  /// 这类主要功能，也不改数据面参数。
  bool batterySaver = false;

  // ---- 节点测速 (latency, ms, per node server) ----
  // Missing = not probed yet; null = the probe got no answer.
  final Map<String, int?> latency = {};
  // Large subscriptions must not exhaust the process's sockets. All refresh
  // gestures share one batch, including results that have already arrived.
  static const _probeLimit = 16;
  final _probeQueue = Queue<String>();
  final _batchServers = <String>{};
  int _activeProbes = 0;
  Completer<void>? _probeDone;

  Future<void> probeLatencies() {
    for (final node in nodes) {
      if (node.server.isNotEmpty && _batchServers.add(node.server)) {
        _probeQueue.add(node.server);
      }
    }
    final done = _probeDone ??= Completer<void>();
    _pumpProbes();
    return done.future;
  }

  void _pumpProbes() {
    while (_foreground &&
        _activeProbes < _probeLimit &&
        _probeQueue.isNotEmpty) {
      _activeProbes++;
      unawaited(_probeLatency(_probeQueue.removeFirst()));
    }
    if (_activeProbes == 0 && _probeQueue.isEmpty) {
      _batchServers.clear();
      _probeDone?.complete();
      _probeDone = null;
    }
  }

  Future<void> _probeLatency(String server) async {
    try {
      final ms = await _rttMs(server);
      if (!_batchServers.contains(server)) return;
      if (!latency.containsKey(server) || latency[server] != ms) {
        latency[server] = ms;
        notifyListeners();
      }
    } finally {
      _activeProbes--;
      _pumpProbes();
    }
  }

  void _pruneProbes() {
    if (_probeDone == null && latency.isEmpty) return;
    final saved = {for (final node in nodes) node.server};
    latency.removeWhere((server, _) => !saved.contains(server));
    _batchServers.retainAll(saved);
    _probeQueue.retainWhere(saved.contains);
    _pumpProbes();
  }

  /// TCP connect time to the node's host. The tunnel port is UDP only: a
  /// refused reset connect still costs one round trip — but on many paths
  /// that answer is filtered away, so sshd's port (same host, one round
  /// trip) is asked first and the tunnel port stands in when there is none.
  static Future<int?> _rttMs(String server) async {
    final i = server.lastIndexOf(':');
    final host = i > 0 ? server.substring(0, i) : server;
    final port = i > 0 ? int.tryParse(server.substring(i + 1)) ?? 15300 : 15300;
    final ssh = await _connectMs(host, 22);
    if (ssh != null) return ssh;
    return _connectMs(host, port);
  }

  static Future<int?> _connectMs(String host, int port) async {
    final sw = Stopwatch()..start();
    try {
      final sock = await Socket.connect(
        host,
        port,
        timeout: const Duration(seconds: 3),
      );
      sock.destroy();
      return sw.elapsedMilliseconds;
    } on SocketException catch (e) {
      final m = e.message.toLowerCase();
      if (m.contains('refused') || m.contains('reset')) {
        return sw.elapsedMilliseconds;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  // ---- 节点测速 (throughput, Mbit/s, through the running tunnel) ----
  double? speedMbps;
  int speedTtfbMs = 0;
  bool speedTesting = false;
  String speedError = '';

  /// GET /speed: the core downloads 10 MiB through the tunnel and answers
  /// with the rate it saw. The app's own sockets are outside the VPN, so
  /// this is the only way to measure the tunnel from inside the app.
  Future<void> runSpeedTest() async {
    if (speedTesting) return;
    speedTesting = true;
    speedError = '';
    notifyListeners();
    try {
      final raw = await YamabikoCore.tunnelControl('GET', '/speed', '');
      final w = jsonDecode(raw);
      final status = w is Map ? (w['status'] as num?)?.toInt() ?? 0 : 0;
      final body = w is Map ? '${w['body'] ?? ''}' : '';
      Map<String, dynamic>? m;
      try {
        final d = jsonDecode(body);
        if (d is Map) m = d.cast<String, dynamic>();
      } catch (_) {}
      if (status == 200 && m != null && m['ok'] == true) {
        speedMbps = (m['mbps'] as num?)?.toDouble();
        speedTtfbMs = (m['ttfb_ms'] as num?)?.toInt() ?? 0;
      } else {
        final msg = m?['error'];
        speedError = msg == null || '$msg'.isEmpty
            ? '测速失败（${status == 0 ? '未连接' : status}）'
            : '测速失败：$msg';
      }
    } catch (e) {
      speedError = '测速失败：$e';
    } finally {
      speedTesting = false;
      notifyListeners();
    }
  }

  // ---- per-app routing ----
  String perAppMode = 'off'; // off | allow | block
  List<String> perApp = []; // package names (used by allow / block)

  // ---- 分流: name rules, lanes and the subscription ----
  List<NameRule> nameRules = [];
  late final CustomRuleSetStore customSets = CustomRuleSetStore(
    format: RuleFormat.clash,
    filesDir: YamabikoCore.filesDir,
    notify: notifyListeners,
    onChanged: () => _syncPackRules(contentsChanged: true),
  );
  Map<String, String> lanes = {}; // lane name → node name
  String subUrl = '';
  List<String> get subNodes => [
    for (final n in nodes)
      if (n.subscriptionName != null) n.name,
  ];
  String subUpdated = '';

  // ---- 分流: what the running tunnel reports ----
  NamesReport? namesReport; // GET /names: counters and recent decisions
  List<LaneView> lanesLive = const []; // the lanes of the last /status
  List<FlowRow> flows = const []; // GET /flows: the live connections
  bool watchFlows = false; // the 连接 view is on screen: poll the flows
  int _namesTick = 0;

  // ---- rule book ----
  String chnrouteDate = '';
  int chnrouteCount = 0;

  // ---- live connection state ----
  ConnState conn = ConnState.stopped;
  String lastError = '';
  String errorLogs = ''; // what the core logged while the last start failed
  String listening = ''; // e.g. "127.0.0.1:31980"
  String version = '';
  String logBuf = ''; // 诊断日志 accumulated from the core's ring
  String switchingTo = ''; // node name while a 正在切换 banner is up
  DateTime? connectedAt;
  final List<LossSample> lossHistory = []; // last 60s of loss counters

  // ---- metrics ----
  StatsSnapshot? stats;

  // The system VPN can be up before the first exit answers (312+).
  bool waitingForExit = false;
  List<PathStat> paths = const []; // multi-path session paths (control /status)
  // The 流量 page's span: 1 (今日) / 7 (近一周) / 30 (近一月). A new span is
  // fetched at once while connected; each span keeps its last ledger, so
  // switching back shows what was already read.
  int trafficRangeDays = 1;
  final Map<int, TrafficSnapshot?> _trafficSpans = {};
  TrafficSnapshot? get traffic => _trafficSpans[trafficRangeDays];
  set traffic(TrafficSnapshot? s) => _trafficSpans[trafficRangeDays] = s;
  int _trafficTick = 0;
  final _trafficInFlight = <int>{};
  double downKbps = 0;
  double upKbps = 0;
  final List<SpeedPoint> speedHistory = [];
  static const int _historyMax = 90; // ~90 seconds at a 1s poll

  Timer? _pollTimer;
  Timer? _hopTimer;
  List<String> _hopNames = const [];
  int _hopIndex = 0;
  bool _vpnExpected = false;
  // The run page's 累计 counters come from these totals rather than the
  // snapshot: an exit move (端口跳跃) builds a new client in the core and its
  // counters start from zero again (see MetricTotals).
  final MetricTotals totals = MetricTotals();
  int get totalBytesUp => totals.bytesUp;
  int get totalBytesDown => totals.bytesDown;
  int get totalDelivered => totals.delivered;
  int get totalRecovered => totals.recovered;
  DateTime? _lastSample;
  String? _lastActive; // the exit or node in use, from the status body
  // Timer cancellation does not cancel platform calls already in flight.
  int _pollEpoch = 0;
  int? _busyEpoch;

  // ---- app update ----
  UpdateInfo? updateAvailable; // a newer build than this one
  bool updateChecking = false;
  String updatePhase = ''; // '' | 'downloading' | 'ready'
  String updateRoute = '';
  int updateSpeed = 0;
  int updateGot = 0;
  int updateTotal = 0;
  String updateError = '';
  String updatePath = ''; // the downloaded package, when ready

  NodeConfig? get activeNode => (activeIndex >= 0 && activeIndex < nodes.length)
      ? nodes[activeIndex]
      : null;

  bool get isConnected => conn == ConnState.connected;
  bool get isBusy => conn == ConnState.starting;
  bool get needsAppSelection => perAppMode == 'allow' && perApp.isEmpty;

  /// How long the current connection has been up.
  Duration get uptime => connectedAt == null
      ? Duration.zero
      : DateTime.now().difference(connectedAt!);

  // ---------------------------------------------------------------- lifecycle

  Future<void> load() async {
    final sp = await SharedPreferences.getInstance();
    final savedSeed = sp.getInt('tunnelAddressSeed');
    if (savedSeed == null) {
      await sp.setInt('tunnelAddressSeed', _addressSeed);
    } else {
      _addressSeed = savedSeed;
    }
    final raw = sp.getString('nodes');
    if (raw != null && raw.isNotEmpty) {
      try {
        final list = jsonDecode(raw) as List;
        nodes = list
            .map((e) => NodeConfig.fromJson(e as Map<String, dynamic>))
            .toList();
      } catch (_) {
        nodes = <NodeConfig>[];
      }
    } else {
      nodes = <NodeConfig>[];
    }
    _pruneProbes();
    activeIndex = sp.getInt('active') ?? 0;
    if (activeIndex < 0 || activeIndex >= nodes.length) activeIndex = 0;
    split = (sp.getString('split') ?? 'rule') == 'global'
        ? SplitMode.global
        : SplitMode.rule;
    themeMode = sp.getString('theme') ?? 'auto';
    palette = sp.getString('palette') ?? 'nozomi';
    // 2.3.0 moved the default palette from Yamabiko green to Nozomi navy (the
    // ClashMetaForAndroid look). Older versions wrote the palette on every
    // save, even when not picked. Persist the migration before marking it done.
    if (!(sp.getBool('paletteNozomi') ?? false)) {
      if (palette == 'yamabiko') {
        palette = 'nozomi';
        await sp.setString('palette', palette);
      }
      await sp.setBool('paletteNozomi', true);
    }
    ipLookup = sp.getBool('ipLookup') ?? true;
    batterySaver = sp.getBool('batterySaver') ?? false;
    perAppMode = sp.getString('perAppMode') ?? 'off';
    perApp = sp.getStringList('perApp') ?? [];
    nameRules = [];
    try {
      final rawRules = sp.getString('nameRules');
      if (rawRules != null && rawRules.isNotEmpty) {
        nameRules = (jsonDecode(rawRules) as List)
            .map(NameRule.fromJson)
            .whereType<NameRule>()
            .toList();
      }
    } catch (_) {
      nameRules = [];
    }
    // A list rule names a file in this app's private files: an install that
    // was cleared (or restored from a backup) has the rule but not the file,
    // and the core refuses the whole config. Drop such rules on load.
    nameRules = [
      for (final r in nameRules)
        if (!r.isList || File(r.value).existsSync()) r,
    ];
    lanes = {};
    try {
      final rawLanes = sp.getString('lanes');
      if (rawLanes != null && rawLanes.isNotEmpty) {
        final m = jsonDecode(rawLanes);
        if (m is Map) {
          lanes = m.map((k, v) => MapEntry('$k', '$v'));
        }
      }
    } catch (_) {
      lanes = {};
    }
    // 313.91 reserves 'ask', which earlier versions allowed as a lane.
    // Move its rules with it, without taking over an existing lane.
    final askTarget = lanes.remove('ask');
    if (askTarget != null) {
      var suffix = 2;
      while (lanes.containsKey('ask-$suffix')) {
        suffix++;
      }
      final replacement = 'ask-$suffix';
      lanes[replacement] = askTarget;
      for (final rule in nameRules) {
        if (rule.verdict == 'ask') rule.verdict = replacement;
      }
      await _persist(_Pref.nameRules, _Pref.lanes);
    }
    subUrl = sp.getString('subUrl') ?? '';
    migrateSubscriptionNames(nodes, sp.getStringList('subNodes') ?? const []);
    subUpdated = sp.getString('subUpdated') ?? '';
    rulesPackVersion = sp.getString('rulesPackVersion') ?? '';
    try {
      final c = jsonDecode(sp.getString('rulesPackCounts') ?? '{}');
      if (c is Map) {
        rulesPackCounts = c.map((k, v) => MapEntry('$k', (v as num).toInt()));
      }
    } catch (_) {}
    await _loadRuleBook();
    _autoRefreshRuleBook();
    await customSets.load();
    unawaited(customSets.autoRefresh());
    await _syncPackRules();
    await _syncTile(sp);
    // Retire the three independently written preferences (including old keys).
    for (final key in ['tileToml', 'tilePerAppMode', 'tilePerAppJson']) {
      if (sp.containsKey(key)) await sp.remove(key);
    }
    _autoRefreshRulesPack();
    notifyListeners();
    try {
      version = await YamabikoCore.version();
    } catch (_) {
      version = '';
    }
    // A newer build, looked up quietly in the background (the state keeps the
    // last answer for a while: see checkUpdate).
    unawaited(checkUpdate());
    unawaited(_adoptRunningVpn());
  }

  /// The Quick Settings tile can start the VPN while Flutter is not running.
  /// When the UI opens, adopt that tunnel instead of showing "stopped".
  Future<void> _adoptRunningVpn() async {
    if (isBusy || isConnected) return;
    final epoch = _pollEpoch;
    try {
      if (!await YamabikoCore.vpnActive()) return;
      if (epoch != _pollEpoch || isBusy || isConnected) return;
      _settleStopped();
      _resetMetrics();
      _vpnExpected = true;
      conn = ConnState.connected;
      connectedAt = DateTime.now();
      final node = activeNode;
      if (node != null) _startHop(node);
      _startPolling();
      notifyListeners();
    } catch (_) {}
  }

  String _config(NodeConfig node) => buildConfig(
    node,
    split: split,
    addressSeed: _addressSeed,
    ipLookup: ipLookup,
    batterySaver: batterySaver,
    nameRules: nameRules,
    lanes: lanes,
    nodes: nodes,
  );

  // The tile can run without Flutter. Publish the selected node and its app
  // routing in ONE preference, never a mixture of two different revisions.
  Future<void> _syncTile(SharedPreferences sp) async {
    final node = activeNode;
    if (node == null ||
        needsAppSelection ||
        sp.getBool('tileAuthorized') != true) {
      if (sp.containsKey('tileConfig')) await sp.remove('tileConfig');
      return;
    }
    // A malformed legacy address in the lane list can fail URI conversion.
    // Never keep the previous tile target, or prevent editing the bad node.
    final String toml;
    try {
      toml = _config(node);
    } on FormatException {
      await sp.remove('tileConfig');
      return;
    }
    final snapshot = jsonEncode({
      'toml': toml,
      'mode': perAppMode == 'off' ? '' : perAppMode,
      'apps': perApp,
    });
    if (sp.getString('tileConfig') != snapshot) {
      await sp.setString('tileConfig', snapshot);
    }
  }

  // Serialize writes. Changes made together (e.g. mode + app selection)
  // share a flush; those made during a platform call join the next batch.
  // Awaiting a node edit also waits for its selected index and tile snapshot.
  final _dirtyPrefs = <_Pref>{};
  Future<void>? _saving;

  Future<void> _persist(_Pref field, [_Pref? related]) {
    _dirtyPrefs.add(field);
    if (related != null) _dirtyPrefs.add(related);
    return _saving ??= _flushPrefs();
  }

  Future<void> _flushPrefs() async {
    try {
      final sp = await SharedPreferences.getInstance();
      while (_dirtyPrefs.isNotEmpty) {
        final batch = _dirtyPrefs.toSet();
        _dirtyPrefs.clear();
        // Generating a tile config can encode all nodes and randomize hop
        // ports. Appearance changes must not touch the tunnel configuration.
        if (batch.any((f) => f != _Pref.theme && f != _Pref.palette)) {
          await _syncTile(sp);
        }
        if (batch.contains(_Pref.nodes)) {
          final saved = await sp.setString(
            'nodes',
            jsonEncode(nodes.map((n) => n.toJson()).toList()),
          );
          // Only retire legacy labels once the nodes contain their origins.
          if (saved && sp.containsKey('subNodes')) await sp.remove('subNodes');
        }
        if ((batch.contains(_Pref.nodes) || batch.contains(_Pref.active)) &&
            sp.getInt('active') != activeIndex) {
          await sp.setInt('active', activeIndex);
        }
        if (batch.contains(_Pref.split)) {
          await sp.setString('split', split.name);
        }
        if (batch.contains(_Pref.theme)) await sp.setString('theme', themeMode);
        if (batch.contains(_Pref.palette)) {
          await sp.setString('palette', palette);
        }
        if (batch.contains(_Pref.ipLookup)) {
          await sp.setBool('ipLookup', ipLookup);
        }
        if (batch.contains(_Pref.batterySaver)) {
          await sp.setBool('batterySaver', batterySaver);
        }
        if (batch.contains(_Pref.perAppMode)) {
          await sp.setString('perAppMode', perAppMode);
        }
        if (batch.contains(_Pref.perApp)) {
          await sp.setStringList('perApp', perApp);
        }
        if (batch.contains(_Pref.nameRules)) {
          await sp.setString(
            'nameRules',
            jsonEncode(nameRules.map((r) => r.toJson()).toList()),
          );
        }
        if (batch.contains(_Pref.lanes)) {
          await sp.setString('lanes', jsonEncode(lanes));
        }
        if (batch.contains(_Pref.subscription)) {
          await sp.setString('subUrl', subUrl);
          await sp.setString('subUpdated', subUpdated);
        }
      }
    } finally {
      _saving = null;
    }
  }

  // Android may be showing the consent dialog. Never issue a concurrent
  // startVpn: the plugin has just one pending permission result.
  bool _restartRequested = false;

  Future<bool> _openVpn(NodeConfig node) async {
    // 端口跳跃: with a range the exit port is drawn at random from it, and a
    // timed-out attempt is tried once more with a fresh port — the path may
    // drop just the port that was tried.
    final tries =
        node.hopRange == null ||
            node.needsNodeSpec ||
            (split == SplitMode.rule && lanes.isNotEmpty) ||
            batterySaver
        ? 1
        : 2;
    for (var i = 0; ; i++) {
      // A failed attempt may have left the system VPN up. The old adapter
      // must be down before starting another one.
      try {
        await YamabikoCore.stopVpn();
      } catch (_) {}
      if (needsAppSelection) {
        throw Exception('请在「分应用代理」中至少选择一个应用，或关闭「仅选中」');
      }
      try {
        return await YamabikoCore.startVpn(
          _config(node),
          perAppMode: perAppMode == 'off' ? '' : perAppMode,
          perApp: perApp,
        );
      } catch (e) {
        final msg = _cleanError(e.toString());
        if (!msg.contains('did not come up') || i + 1 >= tries) rethrow;
      }
    }
  }

  Future<void> start() async {
    if (activeNode == null || isBusy || isConnected) return;
    conn = ConnState.starting;
    lastError = '';
    errorLogs = '';
    notifyListeners();
    try {
      bool up;
      do {
        _restartRequested = false;
        final node = activeNode;
        if (node == null) {
          await stop();
          return;
        }
        up = await _openVpn(node);
        if (!up) break; // Don't prompt again after a denial.
        final sp = await SharedPreferences.getInstance();
        await sp.setBool('tileAuthorized', true);
        await _syncTile(sp);
        // Coalesce edits made during this start. Only publish the final
        // session and start its timers once it has the current settings.
      } while (_restartRequested);
      if (up) {
        _vpnExpected = true;
        conn = ConnState.connected;
        connectedAt = DateTime.now();
        _resetMetrics();
        _startPolling();
        _startHop(activeNode!);
      } else {
        _vpnExpected = false;
        conn = ConnState.error;
        lastError = '系统 VPN 未获授权（或另一 VPN 正在运行）—— 再点「连接」并在弹窗里允许';
        try {
          await YamabikoCore.stopVpn();
        } catch (_) {}
        try {
          errorLogs = await YamabikoCore.logs();
        } catch (_) {
          errorLogs = '';
        }
      }
    } catch (e) {
      _vpnExpected = false;
      _stopHop();
      conn = ConnState.error;
      lastError = _cleanError(e.toString());
      // Keep what the core logged up to the failure (handshake retries and
      // the reason it gave up): the error box opens it for reading back.
      try {
        errorLogs = await YamabikoCore.logs();
      } catch (_) {
        errorLogs = '';
      }
      try {
        await YamabikoCore.stopVpn();
      } catch (_) {}
    }
    switchingTo = '';
    notifyListeners();
  }

  Future<void> stop() async {
    _stopPolling();
    _stopHop();
    _vpnExpected = false;
    try {
      await YamabikoCore.stopVpn();
    } catch (_) {}
    _settleStopped();
    notifyListeners();
  }

  /// A tunnel lowered on purpose (the app's button or the notification's 断开
  /// action): everything back to what it was before connecting, no error kept.
  void _settleStopped() {
    conn = ConnState.stopped;
    connectedAt = null;
    lastError = '';
    errorLogs = '';
    listening = '';
    stats = null;
    waitingForExit = false;
    paths = const [];
    lanesLive = const [];
    namesReport = null;
    flows = const [];
    downKbps = 0;
    upKbps = 0;
    speedHistory.clear();
  }

  Future<void> restart() async {
    if (isBusy) {
      _restartRequested = true;
    } else if (isConnected) {
      conn = ConnState.starting; // coalesce edits during teardown, too
      await stop();
      await start();
    }
  }

  // ---------------------------------------------------------------- node edits

  Future<void> addNode(NodeConfig n) async {
    nodes.add(n);
    if (nodes.length == 1) activeIndex = 0;
    await _persist(_Pref.nodes);
    notifyListeners();
  }

  Future<void> updateNode(int index, NodeConfig n) async {
    if (index < 0 || index >= nodes.length) return;
    final oldName = nodes[index].name;
    final usedByLane = lanes.containsValue(oldName);
    final oldServer = nodes[index].server;
    nodes[index] = n;
    if (oldServer != n.server) _pruneProbes();
    // Lanes refer to display names. Only retarget an unambiguous rename.
    final renamed =
        usedByLane && oldName != n.name && !nodes.any((e) => e.name == oldName);
    if (renamed) {
      lanes = lanes.map(
        (lane, target) => MapEntry(lane, target == oldName ? n.name : target),
      );
    }
    await _persist(_Pref.nodes, renamed ? _Pref.lanes : null);
    notifyListeners();
    if (index == activeIndex || (usedByLane && split == SplitMode.rule)) {
      await restart();
    }
  }

  // Moving a row is not a node switch: keep the selected object, including
  // when another node has the same name and address. Never restart the VPN.
  Future<void> moveNode(int from, int to) async {
    if (from == to ||
        from < 0 ||
        to < 0 ||
        from >= nodes.length ||
        to >= nodes.length) {
      return;
    }
    nodes.insert(to, nodes.removeAt(from));
    if (activeIndex == from) {
      activeIndex = to;
    } else if (from < activeIndex && activeIndex <= to) {
      activeIndex--;
    } else if (to <= activeIndex && activeIndex < from) {
      activeIndex++;
    }
    notifyListeners();
    await _persist(_Pref.nodes);
  }

  Future<void> removeNode(int index) async {
    if (index < 0 || index >= nodes.length) return;
    if (index == activeIndex && (isConnected || isBusy)) return;
    nodes.removeAt(index);
    _pruneProbes();
    if (index < activeIndex) activeIndex--;
    if (activeIndex >= nodes.length) {
      activeIndex = nodes.isEmpty ? 0 : nodes.length - 1;
    }
    // A Dismissible must leave the tree before the next frame, even while
    // storage is busy saving the new selection.
    notifyListeners();
    await _persist(_Pref.nodes);
  }

  void setActive(int index) {
    if (isBusy) return;
    if (index < 0 || index >= nodes.length || index == activeIndex) return;
    activeIndex = index;
    unawaited(_persist(_Pref.active));
    if (conn == ConnState.connected) {
      switchingTo = nodes[index].name;
      restart();
    }
    notifyListeners();
  }

  // ------------------------------------------------------------- preferences

  void setSplit(SplitMode mode) {
    if (mode == split) return;
    split = mode;
    unawaited(_persist(_Pref.split));
    notifyListeners();
    unawaited(restart());
  }

  // ------------------------------------------------------------- app update

  bool _sameDownloads(UpdateInfo info) {
    final current = updateAvailable;
    return current != null &&
        current.apks.length == info.apks.length &&
        info.apks.entries.every(
          (e) => current.forAbi(e.key)?.sha256 == e.value.sha256,
        );
  }

  /// Looks for a newer build than this one. Without [manual] the last answer
  /// is kept six hours before the network is asked again.
  Future<void> checkUpdate({bool manual = false}) async {
    if (updateChecking || updatePhase == 'downloading') return;
    if (!manual) {
      final sp = await SharedPreferences.getInstance();
      final last = sp.getInt('updateCheckedAt') ?? 0;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - last < 6 * 3600 * 1000) return;
    }
    updateChecking = true;
    updateError = '';
    notifyListeners();
    try {
      final info = await fetchUpdateInfo();
      if (info == null) {
        updateError = '检查更新失败，请检查网络';
      } else {
        if (info.version != updateAvailable?.version || !_sameDownloads(info)) {
          updatePath = '';
          updatePhase = '';
        }
        updateAvailable = compareVersions(info.version, kAppVersion) > 0
            ? info
            : null;
        if (updateAvailable == null) {
          updatePhase = '';
          updatePath = '';
        }
        final sp = await SharedPreferences.getInstance();
        await sp.setInt(
          'updateCheckedAt',
          DateTime.now().millisecondsSinceEpoch,
        );
      }
    } catch (_) {
      updateError = '检查更新失败，请检查网络';
    } finally {
      updateChecking = false;
      notifyListeners();
    }
  }

  /// Downloads the newer build's package for this device's ABI into the
  /// app's cache, checking its SHA-256, and leaves the path in [updatePath].
  Future<String> downloadUpdate({bool preferProxy = false}) async {
    final info = updateAvailable;
    if (info == null) throw StateError('没有可用的更新');
    if (updatePhase == 'downloading') return updatePath;
    updatePhase = 'downloading';
    updatePath = '';
    updateRoute = '';
    updateSpeed = 0;
    updateGot = 0;
    updateTotal = 0;
    updateError = '';
    notifyListeners();
    try {
      final abi = await YamabikoCore.abi();
      var previous = 0;
      final clock = Stopwatch()..start();
      final ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        updateSpeed =
            ((updateGot - previous) * 1000) ~/ (clock.elapsedMilliseconds + 1);
        previous = updateGot;
        clock.reset();
        notifyListeners();
      });
      late final String path;
      try {
        path = await downloadUpdatePackage(
          info,
          abi,
          connected: isConnected,
          preferProxy: preferProxy,
          onRoute: (name) {
            previous = updateGot = updateSpeed = 0;
            clock.reset();
            updateRoute = name;
            notifyListeners();
          },
          onProgress: (got, total) {
            updateGot = got;
            updateTotal = total;
          },
        );
      } finally {
        ticker.cancel();
      }
      updatePath = path;
      updatePhase = 'ready';
      notifyListeners();
      return path;
    } catch (e) {
      updatePhase = '';
      updateError = _cleanError(e.toString());
      notifyListeners();
      rethrow;
    }
  }

  /// Hands the downloaded package to the system installer. False when the
  /// system first has to be told that this app may install packages: that
  /// switch's screen was opened, and the answer is to tap 安装 again.
  Future<bool> installUpdate() async {
    if (updatePath.isEmpty) return false;
    if (!await YamabikoCore.canInstall()) {
      await YamabikoCore.openInstallSettings();
      return false;
    }
    return YamabikoCore.installApk(updatePath);
  }

  void setThemeMode(String v) {
    if (themeMode == v) return;
    themeMode = v;
    unawaited(_persist(_Pref.theme));
    notifyListeners();
  }

  void setPalette(String v) {
    if (palette == v) return;
    palette = v;
    unawaited(_persist(_Pref.palette));
    notifyListeners();
  }

  // ------------------------------------------------------------ per-app routing

  void setPerAppMode(String v) {
    if (perAppMode == v) return;
    perAppMode = v;
    if (isBusy) _restartRequested = true;
    unawaited(_persist(_Pref.perAppMode));
    notifyListeners();
  }

  void setPerApp(List<String> packages) {
    if (listEquals(perApp, packages)) return;
    perApp = List<String>.from(packages);
    if (isBusy) _restartRequested = true;
    unawaited(_persist(_Pref.perApp));
    notifyListeners();
  }

  void setIpLookup(bool v) {
    if (ipLookup == v) return;
    ipLookup = v;
    if (isBusy) _restartRequested = true;
    unawaited(_persist(_Pref.ipLookup));
    notifyListeners();
  }

  /// 省电模式: one path, no FEC, no port hop, no ip-api lookups. Those cost a
  /// handshake every 30 s, keepalive trains on idle paths and a 25 ms FEC
  /// tick — what drains the battery while the screen is off.
  void setBatterySaver(bool v) {
    if (batterySaver == v) return;
    batterySaver = v;
    unawaited(_persist(_Pref.batterySaver));
    notifyListeners();
    unawaited(restart());
  }

  // ------------------------------------------------------------- 分流: names

  /// Shared by both rule editors and traffic candidates. Re-read the list
  /// after validation: an asynchronous pack refresh may have replaced it.
  Future<String?> saveManualRule(
    String kind,
    String input,
    String verdict, {
    NameRule? original,
  }) async {
    final NameRule rule;
    try {
      rule = NameRule.manual(kind, input, verdict);
    } on FormatException catch (e) {
      return e.message;
    }
    if (NameRule.isPattern(rule.kind)) {
      try {
        final err = await YamabikoCore.checkPattern(rule.value);
        if (err.isNotEmpty) return '正则无效（Go RE2）：$err';
      } catch (_) {
        return '正则校验失败，请重试';
      }
    }
    if (!NameRule.verdicts.contains(verdict) && !lanes.containsKey(verdict)) {
      return '通道不存在';
    }
    final rules = [...nameRules];
    final i = original == null ? -1 : rules.indexOf(original);
    if (original != null && i < 0) return '规则已变更，请重新选择';
    for (final r in rules) {
      if (identical(r, original) || r.kind != rule.kind) continue;
      final same = NameRule.isPattern(rule.kind)
          ? r.value == rule.value
          : r.value.toLowerCase() == rule.value.toLowerCase();
      if (same) {
        return r.verdict == rule.verdict ? '已存在相同规则' : '已有不同走向的规则，请在手动规则中编辑';
      }
    }
    if (i < 0) {
      rules.add(rule);
    } else {
      rules[i] = rule;
    }
    await setNameRules(rules);
    return null;
  }

  /// Replaces the name rules; a running tunnel picks them up on a restart.
  Future<void> setNameRules(List<NameRule> rules) async {
    nameRules = rules;
    await _persist(_Pref.nameRules);
    notifyListeners();
    if (split == SplitMode.rule) await restart();
  }

  // ---- 规则包（10 个域名列表，自动下载，每天检查更新） ----

  /// Where the pack and its manifest live.
  static const rulesPackBase = 'https://dl.1122275.xyz/rules';

  /// The manifest's version (its date) and how many entries its lists hold.
  String rulesPackVersion = '';
  Map<String, int> rulesPackCounts = const {};
  bool rulesPackBusy = false;

  int get rulesPackTotal => rulesPackCounts.values.fold(0, (a, b) => a + b);

  /// Fetches manifest.json, downloads the lists the phone does not have in
  /// that exact form (first run: all of them), then points the list rules
  /// at files/lists/*. Returns "" or why it failed.
  Future<String> refreshRulesPack() async {
    if (rulesPackBusy) return '正在更新中';
    rulesPackBusy = true;
    notifyListeners();
    try {
      final dir = await YamabikoCore.filesDir();
      if (dir.isEmpty) return '取不到应用目录';
      final folder = Directory('$dir/lists');
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 15)
        ..userAgent = 'yamabiko';
      try {
        final pack = await installRulesPack(
          folder,
          (file) => _packFetch(client, '$rulesPackBase/$file'),
        );
        await _syncPackRules(contentsChanged: pack.changed);
        final sp = await SharedPreferences.getInstance();
        await sp.setString('rulesPackVersion', pack.version);
        await sp.setString('rulesPackCounts', jsonEncode(pack.counts));
        await sp.setInt(
          'rulesPackCheckedAt',
          DateTime.now().millisecondsSinceEpoch,
        );
        rulesPackVersion = pack.version;
        rulesPackCounts = pack.counts;
        return '';
      } finally {
        client.close(force: true);
      }
    } catch (e) {
      return _cleanError('$e');
    } finally {
      rulesPackBusy = false;
      notifyListeners();
    }
  }

  Future<List<int>> _packFetch(HttpClient c, String url) async {
    final req = await c
        .getUrl(Uri.parse(url))
        .timeout(const Duration(seconds: 20));
    final resp = await req.close().timeout(const Duration(seconds: 30));
    if (resp.statusCode != 200) {
      throw HttpException('HTTP ${resp.statusCode}');
    }
    final limit = url.endsWith('/manifest.json') ? 1 << 20 : 32 << 20;
    final out = BytesBuilder(copy: false);
    await for (final chunk in resp.timeout(const Duration(seconds: 60))) {
      if (out.length + chunk.length > limit) {
        throw const FormatException('规则包文件过大');
      }
      out.add(chunk);
    }
    return out.takeBytes();
  }

  /// Makes the list rules match the pack: one file rule per
  /// list on disk, in [kRuleLists] order (later wins), keeping the
  /// hand-written rules as they are. Writes nothing when already right.
  Future<void> _syncPackRules({bool contentsChanged = false}) async {
    final dir = await YamabikoCore.filesDir();
    if (dir.isEmpty) return;
    final manual = [
      for (final r in nameRules)
        if (!r.isList) r,
    ];
    final want = <NameRule>[
      for (final l in kRuleLists)
        if (File('$dir/lists/${l.file}').existsSync())
          NameRule(NameRule.listKind, '$dir/lists/${l.file}', l.verdict),
    ];
    final custom = <NameRule>[
      for (final f in customSets.files)
        if (File(f.path).existsSync())
          NameRule(NameRule.clashListKind, f.path, f.verdict),
    ];
    final next = [...manual, ...want, ...custom];
    var same = next.length == nameRules.length;
    if (same) {
      for (var i = 0; i < next.length; i++) {
        final a = next[i], b = nameRules[i];
        if (a.kind != b.kind || a.value != b.value || a.verdict != b.verdict) {
          same = false;
          break;
        }
      }
    }
    if (!same) {
      await setNameRules(next);
    } else if (contentsChanged && split == SplitMode.rule) {
      // The core reads local lists at startup, even when the paths stay put.
      await restart();
    }
  }

  /// The pack is checked at most once a day, quietly, when the app opens.
  Future<void> _autoRefreshRulesPack() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final last = sp.getInt('rulesPackCheckedAt') ?? 0;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (last != 0 && now - last < const Duration(days: 1).inMilliseconds) {
        return;
      }
      await refreshRulesPack();
    } catch (_) {}
  }

  /// GET /names/try?name=N — which way a name would go and why.
  Future<(String, String)> tryName(String name) async {
    final raw = await YamabikoCore.tunnelControl(
      'GET',
      '/names/try?name=${Uri.encodeQueryComponent(name)}',
      '',
    );
    final w = jsonDecode(raw);
    if (w is Map && w['status'] == 200) {
      final m = jsonDecode('${w['body'] ?? ''}');
      if (m is Map) return ('${m['verdict'] ?? ''}', '${m['by'] ?? ''}');
    }
    throw StateError('查询失败');
  }

  // ------------------------------------------------------------ 分流: lanes

  // Both editors pass a trimmed, lower-case name. Match names.LaneName:
  // accepting a reserved verdict here makes the whole tunnel fail to start.
  String? newLaneError(String name) {
    if (!RegExp(r'^[a-z0-9_-]{1,32}$').hasMatch(name)) {
      return '通道名限 1–32 位字母、数字、- 或 _';
    }
    if (const {...NameRule.verdicts, 'reject', 'smart', 'ask'}.contains(name)) {
      return '这个名字是规则的保留字，请换一个';
    }
    return lanes.containsKey(name) ? '已有同名通道' : null;
  }

  /// Adds or replaces a lane; a running tunnel picks it up on a restart.
  Future<void> setLane(String lane, String node) async {
    lanes = {...lanes, lane: node};
    await _persist(_Pref.lanes);
    notifyListeners();
    if (split == SplitMode.rule) await restart();
  }

  Future<String?> removeLane(String lane) async {
    if (!lanes.containsKey(lane)) return null;
    if (nameRules.any((rule) => rule.verdict == lane)) {
      return '仍有分流规则使用通道 $lane，请先修改或删除对应规则';
    }
    lanes = {...lanes}..remove(lane);
    await _persist(_Pref.lanes);
    notifyListeners();
    if (split == SplitMode.rule) await restart();
    return null;
  }

  /// POST /switch?exit=NODE&lane=LANE — moves one lane to another node while
  /// the tunnel runs (the new node is reached beside the one in use). Returns
  /// "" on success, else the reason. Only rule mode has live lanes.
  Future<String> moveLane(String lane, String node) async {
    if (!lanes.containsKey(lane)) return '通道不存在';
    if (!nodes.any((n) => n.name == node)) return '节点不存在';
    if (!isConnected || split != SplitMode.rule) {
      await setLane(lane, node);
      return '';
    }
    final raw = await YamabikoCore.tunnelControl(
      'POST',
      '/switch?exit=${Uri.encodeQueryComponent(node)}&lane=${Uri.encodeQueryComponent(lane)}',
      '',
    );
    final w = jsonDecode(raw);
    final status = w is Map ? (w['status'] as num?)?.toInt() ?? 0 : 0;
    final body = w is Map ? '${w['body'] ?? ''}' : '';
    if (status != 200) {
      final msg = body.trim();
      return msg.isEmpty ? '切换失败（$status）' : msg;
    }
    final live = LaneView.listFromStatus(body);
    if (live.isNotEmpty) lanesLive = live;
    lanes = {...lanes, lane: node};
    await _persist(_Pref.lanes);
    notifyListeners();
    return '';
  }

  // ------------------------------------------------------ 分流: subscription

  /// Fetches [url] (the saved one when empty), parses its tsubasa:// links
  /// and replaces the nodes the last subscription gave. Returns "" on
  /// success, else the reason.
  Future<String> updateSubscription([String? url]) async {
    final u = (url ?? subUrl).trim();
    if (u.isEmpty) return '订阅链接为空';
    final Uri uri;
    try {
      uri = Uri.parse(u);
    } catch (_) {
      return '订阅链接无效';
    }
    if (uri.scheme != 'http' && uri.scheme != 'https') {
      return '订阅链接需要 http(s)://';
    }
    String text;
    try {
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 15);
      try {
        final req = await client
            .getUrl(uri)
            .timeout(const Duration(seconds: 20));
        req.headers.set('User-Agent', 'yamabiko');
        final resp = await req.close().timeout(const Duration(seconds: 20));
        if (resp.statusCode != 200) {
          return '订阅服务器返回 ${resp.statusCode}';
        }
        text = await resp
            .transform(utf8.decoder)
            .join()
            .timeout(const Duration(seconds: 20));
      } finally {
        client.close(force: true);
      }
    } catch (e) {
      return '订阅更新失败：${_cleanError('$e')}';
    }

    final parsed = parseSubscriptionText(text);
    if (parsed.isEmpty) return '订阅里没有 tsubasa:// 节点';

    final merged = mergeSubscription(nodes, activeIndex, parsed);
    nodes = merged.nodes;
    _pruneProbes();
    activeIndex = merged.active;
    subUrl = u;
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    subUpdated =
        '${now.year}-${two(now.month)}-${two(now.day)} ${two(now.hour)}:${two(now.minute)}';
    await _persist(_Pref.nodes, _Pref.subscription);
    notifyListeners();
    unawaited(restart());
    return '';
  }

  /// The nodes a subscription body holds: plain or base64-wrapped tsubasa://
  /// links, one per line; other lines are skipped.
  static List<NodeConfig> parseSubscriptionText(String text) {
    var body = text.trim();
    if (!body.toLowerCase().contains('tsubasa://')) {
      try {
        final dec = utf8.decode(
          base64Decode(body.replaceAll(RegExp(r'\s+'), '')),
        );
        body = dec;
      } catch (_) {}
    }
    final out = <NodeConfig>[];
    for (final line in body.split(RegExp(r'\r?\n'))) {
      final n = NodeConfig.fromLink(line);
      if (n != null) out.add(n);
    }
    return out;
  }

  // --------------------------------------------------------------- rule book

  Future<void> _loadRuleBook() async {
    try {
      final info = await YamabikoCore.chnrouteInfo(); // "date|count"
      final p = info.split('|');
      chnrouteDate = p.isNotEmpty ? p[0] : '';
      chnrouteCount = p.length > 1 ? (int.tryParse(p[1]) ?? 0) : 0;
    } catch (_) {
      chnrouteDate = '';
      chnrouteCount = 0;
    }
  }

  /// Fetch a fresh China IPv4 list from Loyalsoldier/geoip's cn.txt (the
  /// iOS client's source). Returns "" on success, else the reason it failed.
  Future<String> refreshRuleBook() async {
    try {
      await YamabikoCore.updateChnroute();
    } catch (e) {
      return _cleanError(e.toString());
    }
    await _loadRuleBook();
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setInt('ruleCheckedAt', DateTime.now().millisecondsSinceEpoch);
    } catch (_) {}
    notifyListeners();
    return '';
  }

  /// The rule book refreshes itself every 7 days: when a launch finds the
  /// last successful fetch older than that, pull a new list quietly.
  Future<void> _autoRefreshRuleBook() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final last = sp.getInt('ruleCheckedAt') ?? 0;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (last != 0 && now - last < const Duration(days: 7).inMilliseconds) {
        return;
      }
      // A failed refresh stays silent and is retried on the next launch.
      await refreshRuleBook();
    } catch (_) {}
  }

  // ---------------------------------------------------------------- 端口跳跃

  /// Arm the hop timer: every hopInterval seconds the core is switched to the
  /// next exit of the spread through the control plane (relay.Client's
  /// SwitchTo is make-before-break: the TUN and routes never drop).
  void _startHop(NodeConfig node) {
    _stopHop();
    if (batterySaver) return;
    // With lanes the config lists the nodes themselves (the exits' spread is
    // not there to switch between), so there is nothing to hop over.
    if ((split == SplitMode.rule && lanes.isNotEmpty) || node.needsNodeSpec) {
      return;
    }
    _hopNames = hopExitNames(node);
    _hopIndex = 0;
    if (_hopNames.length < 2) return;
    final secs = node.hopInterval < 1 ? 1 : node.hopInterval;
    _hopTimer = Timer.periodic(Duration(seconds: secs), (_) => _hop());
  }

  void _stopHop() {
    _hopTimer?.cancel();
    _hopTimer = null;
    _hopNames = const [];
    _hopIndex = 0;
  }

  Future<void> _hop() async {
    if (_hopNames.length < 2) return;
    _hopIndex = (_hopIndex + 1) % _hopNames.length;
    final name = _hopNames[_hopIndex];
    try {
      await YamabikoCore.tunnelControl(
        'POST',
        '/switch?exit=${Uri.encodeQueryComponent(name)}',
        '',
      );
    } catch (_) {}
  }

  // ---------------------------------------------------------------- log book

  /// Pulls what the core logged since the last call into [logBuf], the
  /// buffer the 诊断日志 page shows.
  Future<String> pullLogs() async {
    try {
      final fresh = await YamabikoCore.logs();
      if (fresh.trim().isNotEmpty) {
        final joined = logBuf.isEmpty ? fresh : '$logBuf\n$fresh';
        final lines = joined.split('\n');
        logBuf = lines.length <= 500
            ? joined
            : lines.sublist(lines.length - 500).join('\n');
      }
    } catch (_) {}
    notifyListeners();
    return logBuf;
  }

  // ------------------------------------------------------------------ metrics

  bool _foreground = true;

  /// Told by the app's lifecycle when it leaves or returns to the screen.
  /// Only the Flutter-side polling stops off screen; the tunnel, port hopping
  /// and every data-plane path keep running at full speed in the background.
  void setForeground(bool v) {
    if (_foreground == v) return;
    _foreground = v;
    if (v) {
      _pumpProbes();
      if (conn == ConnState.connected) {
        _startPolling();
      } else {
        unawaited(_adoptRunningVpn());
      }
    } else {
      _stopPolling();
    }
  }

  void _startPolling() {
    _stopPolling();
    // A pending VPN start can finish after the app has left the screen.
    if (!_foreground) return;
    // The previous span may have been cached before a long pause. Refresh it
    // on the first sample rather than waiting up to 20 seconds after resume.
    _trafficTick = -1;
    _namesTick = -1;
    _pollTimer = Timer.periodic(const Duration(seconds: 1), (_) => _poll());
    _poll(); // first sample immediately
  }

  void _stopPolling() {
    _pollEpoch++;
    _trafficInFlight.clear();
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  // One poll per session. A slow reply from an old session must not block
  // the first sample of a new one, overwrite its stats or stop its VPN.
  Future<void> _poll() async {
    final epoch = _pollEpoch;
    if (_pollTimer == null || _busyEpoch == epoch) return;
    _busyEpoch = epoch;
    try {
      await _pollOnce(epoch);
    } finally {
      if (_busyEpoch == epoch) _busyEpoch = null;
    }
  }

  Future<void> _disconnected(int epoch, String error) async {
    if (epoch != _pollEpoch) return;
    // A notification or tile stop is not a tunnel failure.
    var byUser = false;
    try {
      byUser = await YamabikoCore.takeUserStop();
    } catch (_) {}
    if (epoch != _pollEpoch) return;
    // The adapter may fail before the native core finishes shutting down.
    // Ask for its reason on either path, never on an intentional disconnect.
    if (!byUser) {
      try {
        final reason = await YamabikoCore.lastError();
        if (reason.isNotEmpty) error = _cleanError(reason);
      } catch (_) {}
      if (epoch != _pollEpoch) return;
    }
    _stopHop();
    _vpnExpected = false;
    try {
      await YamabikoCore.stopVpn();
    } catch (_) {}
    if (epoch != _pollEpoch) return;
    _stopPolling();
    _settleStopped();
    if (!byUser) {
      conn = ConnState.error;
      lastError = error;
    }
    notifyListeners();
  }

  Future<void> _pollOnce(int epoch) async {
    try {
      final running = await YamabikoCore.tunnelRunning();
      if (epoch != _pollEpoch) return;
      if (!running) return await _disconnected(epoch, '连接已断开');
    } catch (_) {}
    if (epoch != _pollEpoch) return;
    if (_vpnExpected) {
      try {
        if (!await YamabikoCore.vpnActive()) {
          return await _disconnected(epoch, '系统 VPN 已断开 —— 再点「连接」重试');
        }
      } catch (_) {}
    }
    if (epoch != _pollEpoch) return;

    // The tunnel's control plane, in process (no port is open): the status
    // body carries both the stats and the per-path table (multi-path
    // sessions only).
    StatsSnapshot? s;
    String? activeNow;
    try {
      final raw = await YamabikoCore.tunnelControl('GET', '/status', '');
      if (epoch != _pollEpoch) return;
      if (raw.isNotEmpty) {
        final w = jsonDecode(raw);
        if (w is Map && w['status'] == 200) {
          final status = TunnelStatus.tryDecode(w['body'] as String);
          if (status != null) {
            paths = status.paths;
            lanesLive = status.lanes;
            activeNow = status.active;
            waitingForExit = status.waiting;
            s = status.stats;
          }
        }
      }
    } catch (_) {}

    // Time the counters, not the slower ledger and name queries below.
    final sampledAt = DateTime.now();

    // The day's ledger (hosts, hours, direct vs proxy) every fourth poll; a
    // multi-day span (7 / 30 days of detail) is heavier to build and to read,
    // so it refreshes every twentieth poll instead (a span is fetched at once
    // when it is chosen).
    if (epoch != _pollEpoch) return;
    _trafficTick++;
    final span = trafficRangeDays;
    if (traffic == null || _trafficTick % (span == 1 ? 4 : 20) == 0) {
      await _pollTraffic(epoch);
      if (epoch != _pollEpoch) return;
    }

    // The names desk (counters, recent decisions) every other poll, and the
    // live connections while the 连接 view is on screen.
    _namesTick++;
    if (namesReport == null || _namesTick % 2 == 0) {
      await _pollNames(epoch);
      if (epoch != _pollEpoch) return;
    }
    if (watchFlows) await _pollFlows(epoch);
    if (epoch != _pollEpoch) return;

    if (s == null) {
      notifyListeners();
      return;
    }

    final beforeUp = totalBytesUp, beforeDown = totalBytesDown;
    // Fold the snapshot into the running totals. A counter below the last
    // reading is a fresh client in the core (an exit move through /switch),
    // whose value is what it has counted so far -- not a counter running
    // backwards. When the status names another exit than last time, the move
    // is plain: the snapshot is a new client's counters whatever their size.
    final moved =
        activeNow != null && _lastActive != null && activeNow != _lastActive;
    if (moved) {
      totals.startClient(s);
    } else {
      totals.fold(s);
    }
    _lastActive = activeNow ?? _lastActive;
    if (_lastSample != null) {
      final dt = sampledAt.difference(_lastSample!).inMilliseconds / 1000.0;
      if (dt > 0.2) {
        // Use the same reset/exit accounting as the cumulative counters.
        final dUp = (totalBytesUp - beforeUp).clamp(0, 1 << 40);
        final dDown = (totalBytesDown - beforeDown).clamp(0, 1 << 40);
        // smooth toward the new instant value rather than jumping
        final newUp = dUp * 8 / 1000 / dt;
        final newDown = dDown * 8 / 1000 / dt;
        upKbps = upKbps * 0.4 + newUp * 0.6;
        downKbps = downKbps * 0.4 + newDown * 0.6;
        speedHistory.add(
          SpeedPoint(sampledAt.millisecondsSinceEpoch / 1000, downKbps, upKbps),
        );
        if (speedHistory.length > _historyMax) {
          speedHistory.removeRange(0, speedHistory.length - _historyMax);
        }
      }
    }
    _lastSample = sampledAt;
    stats = s;
    lossHistory.add(LossSample(sampledAt, totalRecovered, totalDelivered));
    lossHistory.removeWhere(
      (e) => sampledAt.difference(e.at) > const Duration(seconds: 61),
    );
    notifyListeners();
  }

  Future<void> _pollNames(int epoch) async {
    try {
      final raw = await YamabikoCore.tunnelControl('GET', '/names', '');
      if (epoch != _pollEpoch || raw.isEmpty) return;
      final w = jsonDecode(raw);
      if (w is Map && w['status'] == 200) {
        final rep = NamesReport.tryDecode('${w['body'] ?? ''}');
        if (rep != null) namesReport = rep;
      }
    } catch (_) {}
  }

  Future<void> _pollFlows(int epoch) async {
    try {
      final raw = await YamabikoCore.tunnelControl('GET', '/flows', '');
      if (epoch != _pollEpoch || raw.isEmpty) return;
      final w = jsonDecode(raw);
      if (w is Map && w['status'] == 200) {
        flows = FlowRow.listFrom('${w['body'] ?? ''}');
      }
    } catch (_) {}
  }

  Future<void> _pollTraffic(int epoch, {bool notify = false}) async {
    final days = trafficRangeDays;
    if (!_foreground || !_trafficInFlight.add(days)) return;
    try {
      final raw = await YamabikoCore.tunnelControl(
        'GET',
        days == 1 ? '/traffic' : '/traffic?days=$days',
        '',
      );
      if (epoch != _pollEpoch || raw.isEmpty) return;
      final w = jsonDecode(raw);
      if (w is Map && w['status'] == 200) {
        final snap = TrafficSnapshot.tryDecode((w['body'] as String?) ?? '');
        if (snap != null) {
          _trafficSpans[days] = snap;
          // Periodic polls publish once at the end of the sample. A range
          // selected by the user needs its own update only while visible.
          if (notify && days == trafficRangeDays) notifyListeners();
        }
      }
    } catch (_) {
      // Keep the last ledger for this span.
    } finally {
      if (epoch == _pollEpoch) _trafficInFlight.remove(days);
    }
  }

  void setTrafficRangeDays(int v) {
    if (trafficRangeDays == v) return;
    trafficRangeDays = v;
    notifyListeners();
    if (isConnected) unawaited(_pollTraffic(_pollEpoch, notify: true));
  }

  void _resetMetrics() {
    lossHistory.clear();
    totals.reset();
    _lastSample = null;
    _lastActive = null;
    downKbps = 0;
    upKbps = 0;
    speedHistory.clear();
  }

  String _cleanError(String e) {
    e = e.replaceAll(RegExp(r'^PlatformException[^:]*:\s*'), '');
    e = e.replaceAll(RegExp(r'\[yamabiko_core\]\s*'), '');
    e = e.trim();
    if (e.contains('UDP timed out') ||
        e.contains('no answer to the handshake')) {
      e = '$e\n提示：节点没有回应——节点的连接密钥可能已更换（重新导入节点链接），或当前网络不通 UDP。';
    }
    return e;
  }

  @override
  void dispose() {
    _probeQueue.clear();
    _batchServers.clear();
    _pumpProbes();
    _stopPolling();
    _stopHop();
    super.dispose();
  }
}
