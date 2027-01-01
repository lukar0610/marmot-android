// Yamabiko Android client — configuration generation.
//
// The core runs in its adapter mode (yamabiko.RunTunnel): yamabiko's own TOML
// with `tun-addr` set and no `socks-listen`. The VPN service starts the core
// on this text, takes the adapter settings the core returns and raises the
// system VPN on them; the app asks the tunnel about itself through the
// in-process control plane (YamabikoCore.tunnelControl), so no local port is
// opened for metrics or control. The app holds the nodes, picks one, and
// renders this file as a string.

import 'dart:convert';
import 'dart:io' show InternetAddress, InternetAddressType;
import 'dart:math';

import 'models.dart';

// A 312 -multi link specifies a network, not a host. Match firstTunAddr's
// pool, excluding the low addresses and broadcast. Keep the original network
// in the share link. Android blocks IPv6, so use only the IPv4 assignment.
String _tunAddr(String raw, int seed) {
  if (raw.trim().isEmpty) return '10.9.0.2/24';
  final v = raw
      .split(',')
      .map((s) => s.trim())
      .firstWhere((s) => !s.contains(':'), orElse: () => raw.trim());
  if (!v.contains('/')) return '$v/24';
  final parts = v.split('/');
  if (parts.length != 2) return v;
  final ip = InternetAddress.tryParse(parts.first);
  final bits = int.tryParse(parts.last);
  if (ip == null ||
      ip.type != InternetAddressType.IPv4 ||
      bits == null ||
      bits < 8 ||
      bits > 29) {
    return v;
  }
  final size = 1 << (32 - bits);
  final base = ip.rawAddress.fold<int>(0, (a, b) => (a << 8) | b);
  if (base % size != 0) return v; // Fixed address assigned by the server.
  final first = min(64, size ~/ 2);
  final host = base + first + seed % (size - 1 - first);
  final octets = [
    for (final shift in [24, 16, 8, 0]) (host >> shift) & 255,
  ];
  return '${octets.join('.')}/$bits';
}

/// How many ports the config spreads 端口跳跃 across. The client rotates to
/// the next one when a handshake fails, and the app hops on a timer through
/// the control plane's /switch.
const int kHopSpread = 8;

// The core splits an exit on the first '='. Keep the display name intact,
// but use the same delimiter-free identifier for the config and hop timer.
String _exitName(NodeConfig node) => node.name.replaceAll('=', '＝');

/// The exit entries (name, host:port) the config lists for [node]: with
/// 端口跳跃 a spread of random ports from the node's range — the exit forwards
/// the whole range to its service port — otherwise just the node itself.
List<(String, String)> exitList(
  NodeConfig node, {
  Random? rng,
  int spread = kHopSpread,
}) {
  final r = node.hopRange;
  if (node.needsNodeSpec || r == null) return [(_exitName(node), node.server)];
  final rnd = rng ?? Random();
  final span = r.$2 - r.$1 + 1;
  final want = span < spread ? span : spread;
  final ports = <int>{};
  while (ports.length < want) {
    ports.add(r.$1 + rnd.nextInt(span));
  }
  final list = ports.toList();
  return [
    for (var i = 0; i < list.length; i++)
      ('${_exitName(node)}~${i + 1}', node.serverAt(list[i])),
  ];
}

/// The names [exitList] gives its entries (in order) — the set the hop
/// timer switches between through the control plane.
List<String> hopExitNames(NodeConfig node, {int spread = kHopSpread}) {
  final r = node.hopRange;
  if (node.needsNodeSpec || r == null) return const [];
  final span = r.$2 - r.$1 + 1;
  final want = span < spread ? span : spread;
  return [for (var i = 0; i < want; i++) '${_exitName(node)}~${i + 1}'];
}

/// Render a yamabiko adapter-mode configuration for [node].
///
/// The tunnel is the core's own (the same one the command runs with an
/// adapter of its own). `route.china-direct` keeps mainland-China addresses
/// on the phone's network when [SplitMode.rule]: the adapter takes every
/// packet (`route.split = "client"`, since Android cannot exclude networks
/// from a VPN) and the core sends the direct ones out itself through a stack
/// of its own; [SplitMode.global] tunnels everything.
///
/// [nameRules] go into `route.rules`: the names desk decides each name at its
/// DNS question. [lanes] (lane name → node name) need the `nodes` list: every
/// node as a tsubasa:// link and `active` naming the one in use — a lane can
/// only name a node, not an exit. With lanes the node is used as it is:
/// 端口跳跃 spreads one node over several exit names, which a lane cannot name.
String buildConfig(
  NodeConfig node, {
  required SplitMode split,
  int? exitPort,
  int addressSeed = 0,
  bool ipLookup = true,
  bool batterySaver = false,
  List<NameRule> nameRules = const [],
  Map<String, String> lanes = const {},
  List<NodeConfig> nodes = const [],
}) {
  // Both exit-location checks and traffic labels use external lookups.
  final lookup = ipLookup && !batterySaver;
  final useLanes =
      split == SplitMode.rule && lanes.isNotEmpty && nodes.isNotEmpty;
  final exits = batterySaver
      ? <(String, String)>[(_exitName(node), node.server)]
      : exitPort != null
      ? <(String, String)>[(_exitName(node), node.serverAt(exitPort))]
      : exitList(node);
  final b = StringBuffer()
    ..writeln('# generated by Yamabiko for Android — tunnel mode, do not edit')
    ..writeln('password = ${_quoted(node.password)}')
    ..writeln('ask-where = $lookup')
    ..writeln('verbose = true');
  // Keep hello, alternate addresses, UDP port lists and relays per node.
  // Keep hop targets addressable by the same names the /switch timer uses.
  if (useLanes || node.needsNodeSpec || node.browserHello) {
    final spread =
        !useLanes &&
        !node.needsNodeSpec &&
        (exits.length > 1 || (!batterySaver && exitPort != null));
    final specs = useLanes
        ? nodes
        : spread
        ? [
            for (final e in exits)
              node.copyWith(
                name: e.$1,
                server: e.$2,
                browserHello: node.browserHello,
              ),
          ]
        : [node];
    b
      ..writeln('nodes = [${specs.map((n) => _quoted(n.toLink())).join(', ')}]')
      ..writeln('active = ${_quoted(spread ? exits.first.$1 : node.name)}');
  } else {
    b.writeln(
      'exits = [${exits.map((e) => _quoted('${e.$1}=${e.$2}')).join(', ')}]',
    );
  }
  b
    ..writeln('transport = "udp"')
    ..writeln('tun-addr = ${_quoted(_tunAddr(node.tunAddr, addressSeed))}')
    ..writeln('paths = ${batterySaver ? 1 : node.paths}')
    ..writeln('keepalive = "15s"')
    ..writeln('reorder = true');
  if (node.mtu > 0) b.writeln('mtu = ${node.mtu}');
  if (node.look.isNotEmpty) {
    b.writeln('look = "quic"');
    if (node.sni.isNotEmpty) b.writeln('look-name = ${_quoted(node.sni)}');
  }
  b.writeln('');

  // FEC: rebuild lost packets instead of waiting for retransmission.
  // min = 0: a generation asks for one repair to begin with, and for none
  // once the path has long lost nothing — the sender then keeps repairs to
  // where they cost little (a hundredth of a stream, not a sixteenth).
  b
    ..writeln('[fec]')
    ..writeln('enabled = ${batterySaver ? false : node.fec}')
    ..writeln('gen = 16')
    ..writeln('min = 0')
    ..writeln('target = 0.001')
    ..writeln('harq = true')
    ..writeln('');

  // 313 selects the prefix by transport, including for legacy links.
  b
    ..writeln('[obfs]')
    ..writeln('enabled = ${node.look.isEmpty && node.obfs}')
    ..writeln('');

  // The exit takes streams, so proxied TCP ends here and the exit opens its
  // own, carried by the repaired stream layer.
  b
    ..writeln('[streams]')
    ..writeln('tcp = true')
    ..writeln('udp = false')
    ..writeln('');

  // Routing: the core keeps the direct networks out of the tunnel (China
  // addresses in rule mode), and with route.split = "client" every packet
  // comes in so that it can send those out itself; IPv6 is refused at the
  // adapter (applications fall back to IPv4 at once).
  b
    ..writeln('[route]')
    ..writeln('mode = "${split == SplitMode.rule ? 'rules' : 'global'}"')
    ..writeln('china-direct = ${split == SplitMode.rule}')
    ..writeln('split = "client"')
    ..writeln('ipv6 = "block"');
  if (split == SplitMode.rule && nameRules.isNotEmpty) {
    b.writeln('rules = [${nameRules.map((r) => _quoted(r.line)).join(', ')}]');
  }
  b.writeln('');

  // The ledger: with lookup on, the core asks ip-api.com who owns the
  // addresses it has no name for and the app shows that under them.
  b
    ..writeln('[traffic]')
    ..writeln('lookup = $lookup');

  // Lanes: each set to a node by name; a name rule that ends in a lane's name
  // sends what it rules through the tunnel by that node.
  if (useLanes) {
    b
      ..writeln('')
      ..writeln('[lanes]');
    for (final e in lanes.entries) {
      b.writeln('${e.key} = ${_quoted(e.value)}');
    }
  }

  return b.toString();
}

// The core reads double-quoted strings with strconv.Unquote. Encode the
// whole value, including control characters, rather than interpolating it.
String _quoted(String value) => jsonEncode(value);
