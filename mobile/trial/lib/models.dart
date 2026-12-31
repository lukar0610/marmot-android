// Yamabiko Android client — node and metrics models.
//
// A node is one tsubasa exit: name, server (host:port), the connection key
// (password) and the transport options the iOS client's node form exposes.

import 'dart:convert';
import 'dart:io' show InternetAddress;

/// How destinations are sorted onto the direct path or the tunnel.
enum SplitMode { rule, global }

String _mobileLook(String? value) => switch (value?.toLowerCase()) {
  'tls' || 'quic' => 'quic',
  _ => '',
};

// Like subscribe.Node.Ways, allow IP literals and IP:port pairs only.
bool _validWay(String value) {
  if (InternetAddress.tryParse(value) != null) return true;
  final pair = RegExp(r'^(?:\[([^\]]+)\]|([^:]+)):(\d{1,5})$')
      .firstMatch(value);
  if (pair == null) return false;
  final port = int.parse(pair[3]!);
  return port > 0 &&
      port <= 65535 &&
      InternetAddress.tryParse(pair[1] ?? pair[2]!) != null;
}

// Match subscribe.ParsePorts: at most eight distinct, nonzero UDP ports.
bool _validPorts(String value) {
  final parts = value.split(',');
  if (parts.length > 8) return false;
  final seen = <int>{};
  final decimal = RegExp(r'^[0-9]+$');
  for (final part in parts) {
    final text = part.trim();
    if (!decimal.hasMatch(text)) return false;
    final port = int.tryParse(text, radix: 10);
    if (port == null || port < 1 || port > 65535 || !seen.add(port)) {
      return false;
    }
  }
  return true;
}

class NodeConfig {
  final String name;
  final String server; // host:port
  final String password;
  // Original label in the subscription, independent of the local display name.
  // Local metadata only: never included in a share link.
  final String? subscriptionName;
  final String tunAddr; // 内网地址, "" = leave to the core's default
  final int mtu; // 0 = leave to the core's default
  final bool obfs; // 伪装协议 on
  // Legacy link spelling only; 313 selects the wire default.
  final String obfsPrefix;
  final int paths; // 多路径并发
  // System adapters use UDP. Like the core's overUDP, normalize fake-TCP
  // subscriptions to the server's companion UDP listener.
  String get transport => 'udp';
  final String also; // Additional server addresses from a 312 share link.
  final String ports; // Comma-separated UDP ports managed by the core, not hop.
  final String via; // Relay credential: never render it in the UI.
  bool get needsNodeSpec =>
      also.isNotEmpty || ports.isNotEmpty || via.isNotEmpty;
  final String hop; // 端口跳跃, e.g. "15000-15999"
  final int hopInterval; // 端口跳跃 interval in seconds
  final bool fec; // FEC on
  final String sni; // 握手域名 (SNI), "" = core chooses when look is set
  final bool browserHello; // 313 capability advertised in the node link.
  final String look; // 握手伪装（Chrome）: '' 关 | 'quic'（UDP 上）

  const NodeConfig({
    required this.name,
    required this.server,
    required this.password,
    this.subscriptionName,
    this.tunAddr = '',
    this.mtu = 0,
    this.obfs = true,
    this.obfsPrefix = 'none',
    this.paths = 4,
    this.also = '',
    this.ports = '',
    this.via = '',
    this.hop = '',
    this.hopInterval = 30,
    this.fec = true,
    this.sni = '',
    this.look = '',
    this.browserHello = false,
  });

  /// The small tags under the name on the run page.
  List<String> get featureTags {
    final t = <String>[];
    if (look.isNotEmpty) t.add('Chrome 握手');
    if (look.isEmpty && obfs) {
      t.add('UDP 伪装');
    }
    if (paths > 1) t.add('$paths 路并发');
    if (hop.isNotEmpty && !needsNodeSpec) t.add('端口跳跃');
    if (also.isNotEmpty) t.add('多地址');
    if (via.isNotEmpty) t.add('中继');
    return t;
  }

  /// The inclusive (low, high) port range of 端口跳跃, or null when it is
  /// unset or not a valid 「低-高」 range.
  (int, int)? get hopRange {
    final m = RegExp(r'^\s*(\d{1,5})\s*-\s*(\d{1,5})\s*$').firstMatch(hop);
    if (m == null) return null;
    final lo = int.parse(m.group(1)!);
    final hi = int.parse(m.group(2)!);
    if (lo < 1 || hi > 65535 || lo >= hi) return null;
    return (lo, hi);
  }

  /// [server] with its port replaced by [port]; the host part is kept as
  /// written (IPv6 brackets included).
  String serverAt(int port) {
    final i = server.lastIndexOf(':');
    if (i <= 0) return server;
    return '${server.substring(0, i)}:$port';
  }

  /// Parses `tsubasa://密钥@主机:端口?obfs=quic&hop=15000-15999#名称`.
  static NodeConfig? fromLink(String raw) {
    final s = raw.trim();
    if (s.isEmpty || !s.toLowerCase().startsWith('tsubasa://')) return null;
    final u = Uri.tryParse(s);
    if (u == null || u.scheme.toLowerCase() != 'tsubasa') return null;
    if (u.host.isEmpty || !u.hasPort || u.port < 1 || u.port > 65535) {
      return null;
    }
    // Uri decodes query parameters lazily. A bad UTF-8 escape must not abort
    // an entire subscription, or silently change a connection key.
    final String pw, name;
    final Map<String, String> q;
    try {
      pw = Uri.decodeComponent(u.userInfo);
      // Go's url.Values.Get uses the first occurrence of each parameter.
      q = u.queryParametersAll.map(
        (key, values) => MapEntry(key, values.first),
      );
      name = Uri.decodeComponent(u.fragment).trim();
    } on FormatException {
      return null;
    }
    final lookRaw = (q['look'] ?? '').toLowerCase();
    final transport = (q['transport'] ?? '').trim().toLowerCase();
    if (!const {
      '',
      'udp',
      'auto',
      'tcp',
      'faketcp',
      'faketcp-auto',
    }.contains(transport)) {
      return null;
    }
    // Validate the original pair before normalizing it to mobile UDP.
    if (transport == 'faketcp' && lookRaw == 'quic') return null;
    if (lookRaw == 'tls' &&
        !const {'tcp', 'auto', 'faketcp'}.contains(transport)) {
      return null;
    }
    final look = _mobileLook(lookRaw);
    final sni = (q['sni'] ?? '').trim();
    if (lookRaw.isNotEmpty && look.isEmpty) return null;
    final also = (q['also'] ?? '').trim();
    final ports = q['ports'] ?? '';
    final via = q['via'] ?? '';
    // Upstream reads legacy tcp as UDP, but not the old mobile auto alias.
    if (ports.isNotEmpty &&
        (via.isNotEmpty ||
            !const {'', 'udp', 'tcp', 'faketcp-auto'}.contains(transport) ||
            !_validPorts(ports))) {
      return null;
    }
    if (also.isNotEmpty &&
        (via.isNotEmpty ||
            transport == 'faketcp' ||
            !also.split(',').every(_validWay))) {
      return null;
    }
    // Upstream omits obfs entirely when disabled. The manual form's
    // default must not silently change what a subscription requested.
    final obfsRaw = (q['obfs'] ?? '').trim().toLowerCase();
    final obfs = !const {'', 'none', 'off', 'false', '0'}.contains(obfsRaw);
    if (look.isNotEmpty && obfs) return null;
    final host = u.host.contains(':') ? '[${u.host}]' : u.host;

    return NodeConfig(
      name: name.isEmpty ? '$host:${u.port}' : name,
      server: '$host:${u.port}',
      password: pw,
      obfs: obfs,
      obfsPrefix: obfsRaw == 'tls' ? 'tls' : 'none',
      paths: (int.tryParse(q['paths'] ?? '') ?? 4).clamp(1, 8),
      also: also,
      ports: ports,
      via: via,
      hop: (q['hop'] ?? '').trim(),
      fec: (q['fec'] ?? 'true').toLowerCase() != 'false',
      sni: look.isEmpty ? '' : sni,
      look: look,
      browserHello: look.isNotEmpty && q['hello']?.toLowerCase() == 'browser',
      tunAddr: (q['ip'] ?? q['tun'] ?? q['tunAddr'] ?? '').trim(),
    );
  }

  /// The share link for this node (the reverse of [fromLink]).
  String toLink() {
    final i = server.lastIndexOf(':');
    final host = i > 0
        ? server.substring(0, i).replaceAll('[', '').replaceAll(']', '')
        : server;
    final port = i > 0 ? int.tryParse(server.substring(i + 1)) : null;
    final q = <String, String>{};
    if (look.isNotEmpty) {
      q['look'] = look;
      if (browserHello) q['hello'] = 'browser';
    } else {
      q['obfs'] = obfs ? (obfsPrefix == 'tls' ? 'tls' : 'quic') : 'none';
    }
    if (also.isNotEmpty) q['also'] = also;
    if (ports.isNotEmpty) q['ports'] = ports;
    if (via.isNotEmpty) q['via'] = via;
    if (paths != 4) q['paths'] = '$paths';
    if (hop.isNotEmpty) q['hop'] = hop;
    if (look.isNotEmpty && sni.isNotEmpty) q['sni'] = sni;
    if (!fec) q['fec'] = 'false';
    if (tunAddr.isNotEmpty) q['ip'] = tunAddr;
    return Uri(
      scheme: 'tsubasa',
      userInfo: Uri.encodeComponent(password),
      host: host,
      port: port,
      queryParameters: q.isEmpty ? null : q,
      // Uri accepts pre-escaped fragments. Encode literal % sequences so
      // the core reads exactly the same name as the active selection.
      fragment: Uri.encodeComponent(name),
    ).toString();
  }

  Map<String, dynamic> toJson() => {
    'name': name,
    'server': server,
    'password': password,
    if (subscriptionName != null) 'subscriptionName': subscriptionName,
    'tunAddr': tunAddr,
    'mtu': mtu,
    'obfs': obfs,
    'obfsPrefix': obfsPrefix,
    'paths': paths,
    'transport': transport,
    if (also.isNotEmpty) 'also': also,
    if (ports.isNotEmpty) 'ports': ports,
    if (via.isNotEmpty) 'via': via,
    'hop': hop,
    'hopInterval': hopInterval,
    'fec': fec,
    'sni': sni,
    'look': look,
    if (browserHello) 'browserHello': true,
  };

  factory NodeConfig.fromJson(Map<String, dynamic> j) => NodeConfig(
    name: j['name'] as String? ?? '',
    server: j['server'] as String? ?? '',
    password: j['password'] as String? ?? '',
    subscriptionName: j['subscriptionName'] as String?,
    tunAddr: j['tunAddr'] as String? ?? '',
    mtu: (j['mtu'] as num?)?.toInt() ?? 0,
    obfs: j['obfs'] as bool? ?? true,
    obfsPrefix: j['obfsPrefix'] as String? ?? 'none',
    paths: (j['paths'] as num?)?.toInt() ?? 4,
    also: j['also'] as String? ?? '',
    ports: j['ports'] as String? ?? '',
    via: j['via'] as String? ?? '',
    hop: j['hop'] as String? ?? '',
    hopInterval: (j['hopInterval'] as num?)?.toInt() ?? 30,
    fec: j['fec'] as bool? ?? true,
    sni: _mobileLook(j['look'] as String?).isEmpty
        ? ''
        : j['sni'] as String? ?? '',
    look: _mobileLook(j['look'] as String?),
    browserHello: j['browserHello'] == true,
  );

  NodeConfig copyWith({
    String? name,
    String? server,
    String? password,
    String? subscriptionName,
    String? tunAddr,
    int? mtu,
    bool? obfs,
    String? obfsPrefix,
    int? paths,
    String? also,
    String? ports,
    String? via,
    String? hop,
    int? hopInterval,
    bool? fec,
    String? sni,
    String? look,
    bool? browserHello,
  }) => NodeConfig(
    name: name ?? this.name,
    server: server ?? this.server,
    password: password ?? this.password,
    subscriptionName: subscriptionName ?? this.subscriptionName,
    tunAddr: tunAddr ?? this.tunAddr,
    mtu: mtu ?? this.mtu,
    obfs: obfs ?? this.obfs,
    obfsPrefix: obfsPrefix ?? this.obfsPrefix,
    paths: paths ?? this.paths,
    also: also ?? this.also,
    ports: ports ?? this.ports,
    via: via ?? this.via,
    hop: hop ?? this.hop,
    hopInterval: hopInterval ?? this.hopInterval,
    fec: fec ?? this.fec,
    sni: sni ?? this.sni,
    look: look ?? this.look,
    // A different server may still be running an older version.
    browserHello:
        (look ?? this.look).isNotEmpty &&
        (browserHello ??
            (this.browserHello && (server == null || server == this.server))),
  );
}

/// One path's measurement, from the metrics endpoint's `hops` array.
class HopStat {
  final int hop;
  final double minRttMs;
  final double lossPct;
  final double btlBwMbps;
  const HopStat({
    required this.hop,
    required this.minRttMs,
    required this.lossPct,
    required this.btlBwMbps,
  });

  factory HopStat.fromJson(Map<String, dynamic> j) => HopStat(
    hop: (j['hop'] as num?)?.toInt() ?? 0,
    minRttMs: (j['min_rtt_ms'] as num?)?.toDouble() ?? 0,
    lossPct: (j['loss_pct'] as num?)?.toDouble() ?? 0,
    btlBwMbps: (j['btlbw_mbps'] as num?)?.toDouble() ?? 0,
  );
}

/// Decode the control plane's /status body once per sample. Read sections
/// independently: a bad optional path or lane must not hide valid counters.
class TunnelStatus {
  final Map<String, dynamic> _data;
  TunnelStatus._(this._data);

  static TunnelStatus? tryDecode(String body) {
    try {
      final data = jsonDecode(body);
      if (data is Map<String, dynamic>) return TunnelStatus._(data);
    } on FormatException {
      return null;
    }
    return null;
  }

  String? get active => _data['active'] is String ? _data['active'] : null;
  bool get waiting => _data['waiting'] is Map;
  List<PathStat> get paths => _rows(_data['paths'], PathStat.fromJson);
  List<LaneView> get lanes => _rows(_data['lanes'], LaneView.fromJson);

  StatsSnapshot? get stats {
    final raw = _data['stats'];
    if (raw is! Map<String, dynamic>) return null;
    try {
      return StatsSnapshot.fromJson(raw);
    } catch (_) {
      return null;
    }
  }

  static List<T> _rows<T>(Object? raw, T Function(Map<String, dynamic>) read) {
    if (raw is! List) return const [];
    final rows = <T>[];
    for (final row in raw.whereType<Map<String, dynamic>>()) {
      try {
        rows.add(read(row));
      } catch (_) {
        // Ignore just this row, not the other paths or lanes.
      }
    }
    return rows;
  }
}

/// One path of a multi-path session, from the control plane's `/status`
/// (`paths` array — present when the session has more than one path).
class PathStat {
  final int id;
  final bool active;
  final bool dead;
  final int rttMs;
  final double? loss; // fraction 0..1, null until measured
  final int sent;
  final int received;
  const PathStat({
    required this.id,
    required this.active,
    required this.dead,
    required this.rttMs,
    this.loss,
    required this.sent,
    required this.received,
  });

  factory PathStat.fromJson(Map<String, dynamic> j) => PathStat(
    id: (j['id'] as num?)?.toInt() ?? 0,
    active: j['active'] as bool? ?? false,
    dead: j['dead'] as bool? ?? false,
    rttMs: (j['rtt_ms'] as num?)?.toInt() ?? 0,
    loss: (j['loss'] as num?)?.toDouble(),
    sent: (j['sent'] as num?)?.toInt() ?? 0,
    received: (j['received'] as num?)?.toInt() ?? 0,
  );

  /// The `paths` array of a control-plane `/status` body; empty when the
  /// session has a single path (the core only reports it for > 1).
  static List<PathStat> listFromStatus(String body) =>
      TunnelStatus.tryDecode(body)?.paths ?? const [];
}

/// One snapshot of the metrics endpoint (`GET /` on the metrics listener).
class StatsSnapshot {
  final double rttMs;
  final double minRttMs;
  final double btlBwMbps;
  final double lossPct; // residual loss after FEC, percent
  final int delivered;
  final int recovered; // packets FEC rebuilt
  final int bytesUp;
  final int bytesDown;
  final bool secured;
  final int maxWire; // largest wire packet seen, bytes (PMTU)
  final List<HopStat> hops;
  final DateTime at;

  const StatsSnapshot({
    required this.rttMs,
    required this.minRttMs,
    required this.btlBwMbps,
    required this.lossPct,
    required this.delivered,
    required this.recovered,
    required this.bytesUp,
    required this.bytesDown,
    required this.secured,
    this.maxWire = 0,
    required this.hops,
    required this.at,
  });

  factory StatsSnapshot.fromJson(Map<String, dynamic> j) {
    final hopsRaw = j['hops'];
    final hops = <HopStat>[];
    if (hopsRaw is List) {
      for (final h in hopsRaw) {
        if (h is Map<String, dynamic>) hops.add(HopStat.fromJson(h));
      }
    }
    return StatsSnapshot(
      rttMs: (j['rtt_ms'] as num?)?.toDouble() ?? 0,
      minRttMs: (j['min_rtt_ms'] as num?)?.toDouble() ?? 0,
      btlBwMbps: (j['btlbw_mbps'] as num?)?.toDouble() ?? 0,
      lossPct: (j['loss_pct'] as num?)?.toDouble() ?? 0,
      delivered: (j['delivered'] as num?)?.toInt() ?? 0,
      recovered: (j['recovered'] as num?)?.toInt() ?? 0,
      bytesUp: (j['bytes_up'] as num?)?.toInt() ?? 0,
      bytesDown: (j['bytes_down'] as num?)?.toInt() ?? 0,
      secured: j['secured'] as bool? ?? false,
      maxWire: (j['max_wire'] as num?)?.toInt() ?? 0,
      hops: hops,
      at: DateTime.now(),
    );
  }

  /// A 0..100 link-quality score from residual loss and RTT, the figure the
  /// run page shows as 「N 分」. Lower loss and lower RTT score higher.
  int get score {
    if (lossPct <= 0 && rttMs <= 0) return 0;
    final lossPart = (1 - (lossPct / 5.0)).clamp(0.0, 1.0);
    final rttPart = (1 - (rttMs / 400.0)).clamp(0.0, 1.0);
    return ((0.6 * lossPart + 0.4 * rttPart) * 100).clamp(0, 100).round();
  }

  String get transportChannel => 'UDP';

  /// The letter grade beside the score: A at 90+, B at 80+, C at 70+,
  /// D at 60+, E below that.
  String get grade {
    final s = score;
    if (s >= 90) return 'A';
    if (s >= 80) return 'B';
    if (s >= 70) return 'C';
    if (s >= 60) return 'D';
    return 'E';
  }

  /// RTT over the minimum: how far the path swings around its floor.
  int get jitterMs => (rttMs - minRttMs).clamp(0, 99999).round();

  static StatsSnapshot? tryDecode(String body) {
    try {
      final j = jsonDecode(body);
      if (j is Map<String, dynamic>) return StatsSnapshot.fromJson(j);
    } catch (_) {}
    return null;
  }
}

/// Running totals of the core's counters that survive the core starting a new
/// client: an exit move (端口跳跃) through /switch builds a fresh client whose
/// byte and packet counters begin at zero, which is a reset to carry over and
/// not counters running backwards. A value below the last one is read as what
/// the new counter has counted so far.
class MetricTotals {
  int bytesUp = 0;
  int bytesDown = 0;
  int delivered = 0;
  int recovered = 0;
  int _lastUp = 0;
  int _lastDown = 0;
  int _lastDelivered = 0;
  int _lastRecovered = 0;
  bool _haveBase = false;

  /// A new client's counters: moving to another exit (端口跳跃) starts one in
  /// the core, and everything the snapshot holds belongs to the totals.
  /// Unlike [fold], no comparison is made with the last reading — the new
  /// counter may already have passed it if traffic was heavy after the move.
  void startClient(StatsSnapshot s) {
    if (!_haveBase) {
      fold(s);
      return;
    }
    bytesUp += s.bytesUp;
    bytesDown += s.bytesDown;
    delivered += s.delivered;
    recovered += s.recovered;
    _lastUp = s.bytesUp;
    _lastDown = s.bytesDown;
    _lastDelivered = s.delivered;
    _lastRecovered = s.recovered;
  }

  /// Fold one snapshot into the totals.
  void fold(StatsSnapshot s) {
    if (!_haveBase) {
      bytesUp = s.bytesUp;
      bytesDown = s.bytesDown;
      delivered = s.delivered;
      recovered = s.recovered;
      _haveBase = true;
    } else {
      bytesUp += _since(s.bytesUp, _lastUp);
      bytesDown += _since(s.bytesDown, _lastDown);
      delivered += _since(s.delivered, _lastDelivered);
      recovered += _since(s.recovered, _lastRecovered);
    }
    _lastUp = s.bytesUp;
    _lastDown = s.bytesDown;
    _lastDelivered = s.delivered;
    _lastRecovered = s.recovered;
  }

  void reset() {
    bytesUp = 0;
    bytesDown = 0;
    delivered = 0;
    recovered = 0;
    _lastUp = 0;
    _lastDown = 0;
    _lastDelivered = 0;
    _lastRecovered = 0;
    _haveBase = false;
  }

  static int _since(int cur, int prev) => cur >= prev ? cur - prev : cur;
}

/// ---- The day's traffic ledger: control plane GET /traffic. ----

class TrafficHour {
  final int hour;
  final int up;
  final int down;
  final int directUp;
  final int directDown;
  const TrafficHour({
    required this.hour,
    required this.up,
    required this.down,
    required this.directUp,
    required this.directDown,
  });

  int get total => up + down;

  factory TrafficHour.fromJson(Map<String, dynamic> j) => TrafficHour(
    hour: (j['hour'] as num?)?.toInt() ?? 0,
    up: (j['up'] as num?)?.toInt() ?? 0,
    down: (j['down'] as num?)?.toInt() ?? 0,
    directUp: (j['direct_up'] as num?)?.toInt() ?? 0,
    directDown: (j['direct_down'] as num?)?.toInt() ?? 0,
  );
}

class TrafficHost {
  final String host;
  final int up;
  final int down;
  final int directUp;
  final int directDown;
  final bool cn;

  /// Who the address belongs to ("Telegram Messenger Network · AS62014"),
  /// for a host the ledger only knows by address.
  final String label;
  const TrafficHost({
    required this.host,
    required this.up,
    required this.down,
    required this.directUp,
    required this.directDown,
    this.cn = false,
    this.label = '',
  });

  int get total => up + down;
  int get directTotal => directUp + directDown;

  factory TrafficHost.fromJson(Map<String, dynamic> j) => TrafficHost(
    host: (j['host'] as String?) ?? '',
    up: (j['up'] as num?)?.toInt() ?? 0,
    down: (j['down'] as num?)?.toInt() ?? 0,
    directUp: (j['direct_up'] as num?)?.toInt() ?? 0,
    directDown: (j['direct_down'] as num?)?.toInt() ?? 0,
    cn: j['cn'] == true,
    label: (j['label'] as String?) ?? '',
  );
}

/// One application's part of today's traffic, as the system named the owner
/// of its flows.
class TrafficApp {
  final String app;
  final int up;
  final int down;
  final int directUp;
  final int directDown;
  const TrafficApp({
    required this.app,
    required this.up,
    required this.down,
    this.directUp = 0,
    this.directDown = 0,
  });

  int get total => up + down;
  int get directTotal => directUp + directDown;

  factory TrafficApp.fromJson(Map<String, dynamic> j) => TrafficApp(
    app: (j['app'] as String?) ?? '',
    up: (j['up'] as num?)?.toInt() ?? 0,
    down: (j['down'] as num?)?.toInt() ?? 0,
    directUp: (j['direct_up'] as num?)?.toInt() ?? 0,
    directDown: (j['direct_down'] as num?)?.toInt() ?? 0,
  );
}

class TrafficDay {
  final String day;
  final int up;
  final int down;
  final int directUp;
  final int directDown;
  const TrafficDay({
    required this.day,
    required this.up,
    required this.down,
    required this.directUp,
    required this.directDown,
  });

  int get total => up + down;
  int get directTotal => directUp + directDown;

  factory TrafficDay.fromJson(Map<String, dynamic> j) => TrafficDay(
    day: (j['day'] as String?) ?? '',
    up: (j['up'] as num?)?.toInt() ?? 0,
    down: (j['down'] as num?)?.toInt() ?? 0,
    directUp: (j['direct_up'] as num?)?.toInt() ?? 0,
    directDown: (j['direct_down'] as num?)?.toInt() ?? 0,
  );
}

/// The ledger the tunnel keeps for the day: totals, the 24 hours, every
/// destination, and the last days.
class TrafficSnapshot {
  final String day;
  final int up;
  final int down;
  final int directUp;
  final int directDown;
  final List<TrafficHour> hours;
  final List<TrafficHost> hosts;
  final List<TrafficApp> apps;
  final List<TrafficDay> days;

  const TrafficSnapshot({
    required this.day,
    required this.up,
    required this.down,
    required this.directUp,
    required this.directDown,
    this.hours = const [],
    this.hosts = const [],
    this.apps = const [],
    this.days = const [],
  });

  int get total => up + down;
  int get directTotal => directUp + directDown;
  int get proxyTotal => total - directTotal;

  static List<T> _list<T>(dynamic raw, T Function(Map<String, dynamic>) f) {
    final out = <T>[];
    if (raw is List) {
      for (final e in raw) {
        if (e is Map<String, dynamic>) out.add(f(e));
      }
    }
    return out;
  }

  factory TrafficSnapshot.fromJson(Map<String, dynamic> j) {
    return TrafficSnapshot(
      day: (j['day'] as String?) ?? '',
      up: (j['up'] as num?)?.toInt() ?? 0,
      down: (j['down'] as num?)?.toInt() ?? 0,
      directUp: (j['direct_up'] as num?)?.toInt() ?? 0,
      directDown: (j['direct_down'] as num?)?.toInt() ?? 0,
      hours: _list(j['hours'], TrafficHour.fromJson),
      hosts: _list(j['hosts'], TrafficHost.fromJson),
      apps: _list(j['apps'], TrafficApp.fromJson),
      days: _list(j['days'], TrafficDay.fromJson),
    );
  }

  /// Parses /traffic's body; null when it is not a ledger.
  static TrafficSnapshot? tryDecode(String body) {
    try {
      final j = jsonDecode(body);
      if (j is! Map<String, dynamic>) return null;
      if (!j.containsKey('hours') && !j.containsKey('hosts')) return null;
      return TrafficSnapshot.fromJson(j);
    } catch (_) {
      return null;
    }
  }
}

// ------------------------------------------------------------ 分流: names

/// One rule about names: `suffix,example.com,proxy`, `domain,www.a.com,direct`
/// or `keyword,gift,block`. The verdict is direct, proxy, block, or the name
/// of a lane from [lanes].
class NameRule {
  String kind;
  String value;
  String verdict;

  NameRule(this.kind, this.value, this.verdict);

  static const kinds = [
    'suffix',
    'domain',
    'keyword',
    'cidr',
    'regex',
    'ip-regex',
  ];
  static const labels = [
    '域名及子域名',
    '精确域名',
    '关键词',
    'IPv4 / CIDR',
    '域名正则',
    'IPv4 正则',
  ];
  static bool isPattern(String kind) => kind == 'regex' || kind == 'ip-regex';
  static bool directOnly(String kind) => kind == 'cidr' || kind == 'ip-regex';

  /// Auto mode matches a single name or address. Wildcards are explicit.
  static NameRule manual(String kind, String input, String verdict) {
    var value = input.trim();
    if (value.isEmpty || value.contains(RegExp(r'[\r\n]'))) {
      throw const FormatException('请输入单行规则');
    }
    if (kind == 'auto') {
      kind = RegExp(r'^[0-9.]+$').hasMatch(value) || value.contains('/')
          ? 'cidr'
          : value.startsWith('*.')
          ? 'suffix'
          : 'domain';
    }
    if (!kinds.contains(kind) || directOnly(kind) && verdict != 'direct') {
      throw const FormatException('IPv4 规则仅支持直连');
    }
    if (isPattern(kind)) {
      if (utf8.encode(value).length > 1024) {
        throw const FormatException('正则最多 1024 字节');
      }
      return NameRule(kind, value, verdict);
    }
    if (kind == 'cidr') {
      final parts = value.split('/');
      final ip = InternetAddress.tryParse(parts.first);
      final bits = parts.length == 1 ? 32 : int.tryParse(parts.last);
      if (parts.length > 2 ||
          ip == null ||
          ip.rawAddress.length != 4 ||
          ip.address != parts.first ||
          bits == null ||
          bits < 0 ||
          bits > 32 ||
          (parts.length == 2 && parts.last != '$bits')) {
        throw const FormatException('请输入 IPv4 或网段，如 192.0.2.1 或 192.0.2.0/24');
      }
      final bytes = ip.rawAddress.toList();
      for (var i = 0; i < 4; i++) {
        bytes[i] &= (0xff << (8 - (bits - 8 * i).clamp(0, 8))) & 0xff;
      }
      value = '${bytes.join('.')}/$bits';
    } else if (kind == 'keyword') {
      if (RegExp(r'[,\s]').hasMatch(value)) {
        throw const FormatException('关键词中请勿使用空格或逗号');
      }
    } else {
      value = value.toLowerCase().replaceFirst(RegExp(r'\.$'), '');
      if (kind == 'suffix') value = value.replaceFirst(RegExp(r'^\*\.'), '');
      if (value.length > 253 ||
          RegExp(r'^[0-9.]+$').hasMatch(value) ||
          !value
              .split('.')
              .every((l) => RegExp(r'^[a-z0-9_-]{1,63}$').hasMatch(l))) {
        throw const FormatException('请输入域名，不含协议、路径或端口；IP 请选 IPv4');
      }
    }
    return NameRule(kind, value, verdict);
  }

  static const listKind = 'list';
  static const clashListKind = 'clash-list';
  static const _listKinds = {listKind, clashListKind};
  static const verdicts = ['direct', 'proxy', 'block'];
  static const _aliases = {
    'domain-suffix': 'suffix',
    'full': 'domain',
    'domain-keyword': 'keyword',
    'reject': 'block',
  };

  String get line => '$kind,${value.trim()},$verdict';

  /// A managed file rather than a manual rule; its value is the file path.
  bool get isList => _listKinds.contains(kind);

  /// Split at the outer commas to preserve counted repetitions in regexes.
  static NameRule? parse(String line) {
    final first = line.indexOf(','), last = line.lastIndexOf(',');
    if (first < 1 || last <= first) return null;
    final p = [
      line.substring(0, first),
      line.substring(first + 1, last),
      line.substring(last + 1),
    ];
    var kind = p[0].trim().toLowerCase();
    kind = _aliases[kind] ?? kind;
    if (!kinds.contains(kind) && !_listKinds.contains(kind)) return null;
    var verdict = p[2].trim().toLowerCase();
    verdict = _aliases[verdict] ?? verdict;
    if (!isPattern(kind) && p[1].contains(',')) return null;
    if (isPattern(kind) || kind == 'cidr') {
      try {
        return manual(kind, p[1], verdict);
      } on FormatException {
        return null;
      }
    }
    return NameRule(kind, p[1].trim(), verdict);
  }

  Map<String, dynamic> toJson() => {
    'kind': kind,
    'value': value,
    'verdict': verdict,
  };

  static NameRule? fromJson(dynamic j) {
    if (j is! Map) return null;
    final kind = '${j['kind'] ?? ''}';
    final value = '${j['value'] ?? ''}'.trim();
    final verdict = '${j['verdict'] ?? ''}'.trim();
    if ((!kinds.contains(kind) && !_listKinds.contains(kind)) ||
        value.isEmpty ||
        verdict.isEmpty) {
      return null;
    }
    if (isPattern(kind) || kind == 'cidr') {
      return parse('$kind,$value,$verdict');
    }
    return NameRule(kind, value, verdict);
  }
}

/// Only show destinations that actually used the tunnel. Prefer domestic
/// matches, but keep IP-only and unclassified destinations selectable.
List<TrafficHost> candidatesOf(TrafficSnapshot t) {
  final rows = t.hosts.where((h) {
    if (h.total <= h.directTotal) return false;
    try {
      NameRule.manual('auto', h.host, 'direct');
      return true;
    } on FormatException {
      return false;
    }
  }).toList();
  rows.sort((a, b) {
    if (a.cn != b.cn) return a.cn ? -1 : 1;
    return (b.total - b.directTotal).compareTo(a.total - a.directTotal);
  });
  return rows;
}

bool hasDirectRule(List<NameRule> rules, String host) {
  final target = NameRule.manual('auto', host, 'direct');
  return rules.any(
    (r) =>
        r.kind == target.kind &&
        r.value.toLowerCase() == target.value &&
        r.verdict == 'direct',
  );
}

/// One list of the rules pack the app keeps on the phone: the file under
/// files/lists/, what it holds in words, and the verdict its names get.
/// The order of [kRuleLists] is the order the rules are written in — later
/// rules win on a conflict (see the pack's README).
class RuleList {
  final String file;
  final String title;
  final String verdict;
  final int count;
  const RuleList(this.file, this.title, this.verdict, this.count);
}

/// The lists in yamabiko's rules pack (dl.1122275.xyz/rules), newest first
/// glance order: specific lists, then the broad tld-not-cn, direct, and
/// reject last so a blocked name is blocked whatever else names it.
const kRuleLists = <RuleList>[
  RuleList('gfw.txt', 'GFW 被墙域名', 'proxy', 4493),
  RuleList('proxy.txt', '代理常用域名', 'proxy', 26858),
  RuleList('apple.txt', 'Apple 服务', 'direct', 165),
  RuleList('google.txt', 'Google 服务', 'proxy', 112),
  RuleList('icloud.txt', 'iCloud', 'direct', 53),
  RuleList('private.txt', '内网域名', 'direct', 132),
  RuleList('greatfire.txt', 'GreatFire 测试域名', 'proxy', 12),
  RuleList('tld-not-cn.txt', '非中国 TLD', 'proxy', 817),
  RuleList('direct.txt', '国内域名直连', 'direct', 108294),
  RuleList('reject.txt', '广告 / 追踪拦截', 'block', 216499),
];

/// What became of one name: one of the names desk's recent decisions.
class NameDecision {
  final String name, verdict, by, asked, routed, note, lane;
  final List<String> addrs;
  final int count;
  final DateTime? at;

  const NameDecision(
    this.name,
    this.verdict,
    this.by,
    this.asked,
    this.routed,
    this.addrs,
    this.count,
    this.at, [
    this.note = '',
    this.lane = '',
  ]);

  factory NameDecision.fromJson(Map<String, dynamic> j) => NameDecision(
    '${j['name'] ?? ''}',
    '${j['verdict'] ?? ''}',
    '${j['by'] ?? ''}',
    '${j['asked'] ?? ''}',
    '${j['routed'] ?? ''}',
    ((j['addrs'] as List?) ?? const []).map((e) => '$e').toList(),
    (j['count'] as num?)?.toInt() ?? 0,
    DateTime.tryParse('${j['at'] ?? ''}')?.toLocal(),
    '${j['note'] ?? ''}',
    '${j['lane'] ?? ''}',
  );
}

/// GET /names: the desk's counters and its recent decisions.
class NamesReport {
  final bool enabled;
  final Map<String, int> stats;
  final List<NameDecision> recent;

  const NamesReport(this.enabled, this.stats, this.recent);

  int stat(String k) => stats[k] ?? 0;

  static NamesReport? tryDecode(String body) {
    try {
      final j = jsonDecode(body);
      if (j is! Map<String, dynamic> || j['enabled'] != true) return null;
      final stats = <String, int>{};
      final raw = j['stats'];
      if (raw is Map) {
        raw.forEach((k, v) {
          if (v is num) stats['$k'] = v.toInt();
        });
      }
      final recent = <NameDecision>[];
      final rl = j['recent'];
      if (rl is List) {
        for (final e in rl) {
          if (e is Map<String, dynamic>) recent.add(NameDecision.fromJson(e));
        }
      }
      return NamesReport(true, stats, recent);
    } catch (_) {
      return null;
    }
  }
}

/// One lane as /status lists it: the node it is set to, the one actually
/// carrying its new connections, and how that node is doing.
class LaneView {
  final String name, exit, on, problem;
  final bool closed, starting;
  final int rttMs, connections, refused;
  final double loss;

  const LaneView({
    required this.name,
    required this.exit,
    this.on = '',
    this.closed = false,
    this.starting = false,
    this.rttMs = 0,
    this.loss = 0,
    this.connections = 0,
    this.refused = 0,
    this.problem = '',
  });

  factory LaneView.fromJson(Map<String, dynamic> j) => LaneView(
    name: '${j['name'] ?? ''}',
    exit: '${j['exit'] ?? ''}',
    on: '${j['on'] ?? ''}',
    closed: j['closed'] == true,
    starting: j['starting'] == true,
    rttMs: (j['rtt_ms'] as num?)?.toInt() ?? 0,
    loss: (j['loss'] as num?)?.toDouble() ?? 0,
    connections: (j['connections'] as num?)?.toInt() ?? 0,
    refused: (j['refused'] as num?)?.toInt() ?? 0,
    problem: '${j['problem'] ?? ''}',
  );

  /// The lanes of a /status body (empty when the run has none).
  static List<LaneView> listFromStatus(String body) =>
      TunnelStatus.tryDecode(body)?.lanes ?? const [];
}

/// One live connection of the ledger (GET /flows).
class FlowRow {
  final String proto, local, remote, route, app, host;
  final int up, down, seenMs;

  const FlowRow({
    required this.proto,
    required this.local,
    required this.remote,
    this.route = '',
    this.app = '',
    this.host = '',
    this.up = 0,
    this.down = 0,
    this.seenMs = 0,
  });

  int get total => up + down;

  factory FlowRow.fromJson(Map<String, dynamic> j) => FlowRow(
    proto: '${j['proto'] ?? ''}',
    local: '${j['local'] ?? ''}',
    remote: '${j['remote'] ?? ''}',
    route: '${j['route'] ?? ''}',
    app: '${j['app'] ?? ''}',
    host: '${j['host'] ?? ''}',
    up: (j['up'] as num?)?.toInt() ?? 0,
    down: (j['down'] as num?)?.toInt() ?? 0,
    seenMs: (j['seen_ms'] as num?)?.toInt() ?? 0,
  );

  static List<FlowRow> listFrom(String body) {
    try {
      final j = jsonDecode(body);
      if (j is! List) return const [];
      final out = <FlowRow>[];
      for (final e in j) {
        if (e is Map) out.add(FlowRow.fromJson(e.cast<String, dynamic>()));
      }
      return out;
    } catch (_) {
      return const [];
    }
  }
}
