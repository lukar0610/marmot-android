import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:yamabiko_trial/config.dart';
import 'package:yamabiko_trial/models.dart';

void main() {
  test('control status isolates malformed optional rows and counters', () {
    final sample = TunnelStatus.tryDecode('''{
      "active":"demo", "waiting":{}, "stats":{"bytes_down":4096},
      "paths":[null, {"id":"bad"}, {"id":2, "active":true}],
      "lanes":[{"connections":"bad"}, {"name":"work", "connections":3}]
    }''')!;
    expect(sample.active, 'demo');
    expect(sample.waiting, isTrue);
    expect(sample.paths.single.id, 2);
    expect(sample.lanes.single.connections, 3);
    expect(sample.stats?.bytesDown, 4096);
    final bad = TunnelStatus.tryDecode(
      '{"active":1,"stats":{"bytes_down":false},"paths":[{"id":3}]}',
    )!;
    expect(bad.stats, isNull);
    expect(bad.active, isNull);
    expect(bad.paths.single.id, 3);
    expect(TunnelStatus.tryDecode('[]'), isNull);
    expect(TunnelStatus.tryDecode('{'), isNull);
  });

  group('NodeConfig links', () {
    test('parses a tsubasa:// share link', () {
      final n = NodeConfig.fromLink(
        'tsubasa://p%40ss@198.51.100.10:15300?obfs=quic&hop=15000-15999'
        '&paths=4&sni=example.com#%E9%A6%99%E6%B8%AF%E8%8A%82%E7%82%B9',
      );
      expect(n, isNotNull);
      expect(n!.name, '香港节点');
      expect(n.server, '198.51.100.10:15300');
      expect(n.password, 'p@ss');
      expect(n.obfs, isTrue);
      expect(n.obfsPrefix, 'none');
      expect(n.hop, '15000-15999');
      expect(n.paths, 4);
      expect(n.sni, isEmpty);
      expect(n.transport, 'udp');
    });

    test('toLink round-trips through fromLink', () {
      const src = NodeConfig(
        name: 'NL 节点',
        server: '198.51.100.10:15300',
        password: 'a@b:c/d?e=1&f#g',
        hop: '15000-15999',
        paths: 6,
        obfsPrefix: 'tls',
      );
      final back = NodeConfig.fromLink(src.toLink());
      expect(back, isNotNull);
      expect(back!.name, src.name);
      expect(back.server, src.server);
      expect(back.password, src.password);
      expect(back.hop, src.hop);
      expect(back.sni, src.sni);
      expect(back.paths, src.paths);
      expect(back.transport, src.transport);
      expect(back.obfsPrefix, src.obfsPrefix);
    });

    test('plain upstream links stay plain and literal escapes survive', () {
      final plain = NodeConfig.fromLink('tsubasa://pw@h:443#Plain')!;
      expect(plain.obfs, isFalse);
      expect(NodeConfig.fromLink(plain.toLink())!.obfs, isFalse);
      expect(NodeConfig.fromJson({'obfs': true}).obfs, isTrue);
      for (final name in ['A%2FB', '节点%AA', '50% #1']) {
        final n = plain.copyWith(name: name);
        expect(NodeConfig.fromLink(n.toLink())!.name, name);
      }
    });

    test('312 restores legacy transports and removes TCP-only SNI', () {
      for (final tp in ['tcp', 'auto']) {
        final saved = NodeConfig.fromJson({
          'transport': tp,
          'server': 'h:1',
          'sni': 'old.example',
        });
        expect(saved.transport, 'udp');
        expect(saved.sni, isEmpty);
        final n = NodeConfig.fromLink(
          'tsubasa://p@h:1?transport=$tp&look=tls&sni=site.example',
        )!;
        expect(n.look, 'quic');
        expect(n.sni, 'site.example');
        expect(n.toLink(), isNot(contains('transport=')));
        expect(
          buildConfig(n, split: SplitMode.rule),
          contains('look = "quic"'),
        );
      }
      for (final q in [
        'transport=faketcp&look=quic',
        'transport=faketcp&also=192.0.2.1',
        'transport=faketcp-auto&look=tls',
        'transport=unknown',
        'look=tls',
        'look=quic&obfs=tls',
        'look=bad',
        'via=p&also=192.0.2.1',
        'also=host',
        'also=192.0.2.1:65536',
      ]) {
        expect(NodeConfig.fromLink('tsubasa://pw@h:443?$q'), isNull, reason: q);
      }
    });

    test('313.91 validates UDP port lists before mobile normalization', () {
      NodeConfig? parse(String query) =>
          NodeConfig.fromLink('tsubasa://pw@h:443?$query');
      for (final ports in [
        '0',
        '65536',
        '-1',
        '%2B1',
        '0x50',
        '1-2',
        '%20',
        '1,',
        ',1',
        '1,,2',
        '80,080',
        '1,2,3,4,5,6,7,8,9',
      ]) {
        expect(parse('ports=$ports'), isNull, reason: ports);
      }
      for (final query in ['via=p', 'transport=faketcp', 'transport=auto']) {
        expect(parse('ports=80&$query'), isNull, reason: query);
      }
      expect(parse('ports=')!.toLink(), isNot(contains('ports=')));
      expect(parse('ports=80&ports=81')!.ports, '80');
      expect(parse('transport=tcp&ports=80')!.ports, '80');
      final n = parse(
        'transport=faketcp-auto&also=192.0.2.1'
        '&ports=1,%20002%20,3,4,5,6,7,65535',
      )!;
      expect(n.ports, '1, 002 ,3,4,5,6,7,65535');
      expect(NodeConfig.fromLink(n.toLink())!.ports, n.ports);
    });

    test('UDP ports stay per node and take precedence over hop ranges', () {
      final a = NodeConfig.fromLink(
        'tsubasa://pw@h:443?ports=80,8080&hop=1000-1001#A',
      )!;
      final b = a.copyWith(name: 'B', ports: '8443');
      expect(a.needsNodeSpec, isTrue);
      expect(hopExitNames(a), isEmpty);
      expect(exitList(a), [('A', 'h:443')]);
      final single = buildConfig(a, split: SplitMode.global);
      expect(single, contains('nodes = ["${a.toLink()}"]'));
      expect(single, contains('active = "A"'));
      expect(single, isNot(contains('exits =')));
      final lanes = buildConfig(
        a,
        split: SplitMode.rule,
        lanes: {'work': 'B'},
        nodes: [a, b],
      );
      expect(lanes, contains('nodes = ["${a.toLink()}", "${b.toLink()}"]'));
      expect(lanes, contains('[lanes]\nwork = "B"'));
      expect(lanes, isNot(contains('server-ports')));
    });

    test('313.43 mobile transports use UDP with optional SNI', () {
      for (final query in [
        'look=quic',
        'transport=tcp&look=tls',
        'transport=faketcp&look=tls&hello=browser',
        'transport=faketcp-auto&look=quic&also=192.0.2.7',
      ]) {
        final node = NodeConfig.fromLink('tsubasa://pw@h:443?$query#New')!;
        final saved = NodeConfig.fromJson(node.toJson());
        final link = saved.toLink();
        expect(link, isNot(contains('transport=')));
        expect(link, isNot(contains('sni=')));
        final copy = NodeConfig.fromLink(link)!;
        expect(copy.look, 'quic');
        expect(copy.obfs, isFalse);
        expect(copy.browserHello, query.contains('hello=browser'));
        expect(copy.also, query.contains('also=') ? '192.0.2.7' : '');
        final cfg = buildConfig(copy, split: SplitMode.rule);
        expect(cfg, contains('transport = "udp"'));
        expect(cfg, contains('look = "quic"'));
        expect(cfg, isNot(contains('look-name')));
      }
      for (final tp in ['faketcp', 'faketcp-auto']) {
        final node = NodeConfig.fromLink('tsubasa://pw@h:443?transport=$tp')!;
        expect(node.transport, 'udp');
        expect(node.look, isEmpty);
      }
    });

    test(
      '312 retains alternate paths or relay across save, edit and share',
      () {
        for (final q in [
          'also=192.0.2.1,[2001:db8::1]:1234',
          'via=p%2B%40%23',
        ]) {
          final n = NodeConfig.fromLink('tsubasa://pw@h:1?$q#Home')!;
          final saved = NodeConfig.fromJson(n.toJson())
              .copyWith(name: 'Office');
          final copy = NodeConfig.fromLink(saved.toLink())!;
          expect(copy.also, n.also);
          expect(copy.via, n.via);
          final cfg = buildConfig(copy, split: SplitMode.global);
          expect(cfg, contains('nodes = ["tsubasa://'));
          expect(cfg, contains('active = "Office"'));
          expect(cfg, isNot(contains('exits = [')));
        }
      },
    );

    test('312 assigns a stable IPv4 host but shares the original network', () {
      final n = NodeConfig.fromLink('tsubasa://pw@h:1?ip=10.8.0.0%2F24')!;
      expect(NodeConfig.fromLink(n.toLink())!.tunAddr, '10.8.0.0/24');
      String addr(NodeConfig node, int seed) => buildConfig(
        node,
        split: SplitMode.global,
        addressSeed: seed,
      ).split('\n').singleWhere((s) => s.startsWith('tun-addr'));
      expect(addr(n, 0), 'tun-addr = "10.8.0.64/24"');
      expect(addr(n, 190), 'tun-addr = "10.8.0.254/24"');
      expect(addr(n, 191), addr(n, 0));
      expect(
        addr(n.copyWith(tunAddr: '10.0.0.0/29'), 2),
        'tun-addr = "10.0.0.6/29"',
      );
      expect(
        addr(n.copyWith(tunAddr: '10.9.0.9/24,fd09::9/64'), 1),
        'tun-addr = "10.9.0.9/24"',
      );
    });

    test('rejects malformed input', () {
      expect(NodeConfig.fromLink(''), isNull);
      expect(NodeConfig.fromLink('http://198.51.100.10:15300'), isNull);
      expect(NodeConfig.fromLink('tsubasa://pw@198.51.100.10'), isNull);
      expect(NodeConfig.fromLink('not a link'), isNull);
    });

    test('feature tags follow the options', () {
      const n = NodeConfig(
        name: 'n',
        server: 'h:1',
        password: 'p',
        hop: '15000-15999',
        paths: 4,
      );
      expect(n.featureTags, ['UDP 伪装', '4 路并发', '端口跳跃']);

      const quiet = NodeConfig(
        name: 'n',
        server: 'h:1',
        password: 'p',
        obfs: false,
        fec: false,
        paths: 1,
      );
      expect(quiet.featureTags, isEmpty);
    });

    test('look=quic is the Chrome handshake and takes the obfuscation', () {
      final n = NodeConfig.fromLink(
        'tsubasa://pw@198.51.100.10:15300?look=quic&sni=www.example.org#Look',
      );
      expect(n, isNotNull);
      expect(n!.look, 'quic');
      expect(n.obfs, isFalse);
      expect(n.sni, 'www.example.org');
      expect(n.toLink(), contains('look=quic'));
      expect(n.toLink(), contains('sni=www.example.org'));
      expect(n.featureTags, contains('Chrome 握手'));
      final cfg = buildConfig(n, split: SplitMode.rule);
      expect(cfg, contains('look = "quic"'));
      expect(cfg, contains('look-name = "www.example.org"'));
      expect(RegExp(r'\[obfs\]\nenabled = false').hasMatch(cfg), isTrue);
    });

    test(
      '313 links preserve hello through storage, edits and port hopping',
      () {
        final parsed = NodeConfig.fromLink(
          'tsubasa://pw@h:443?look=quic&sni=site.example&hello=browser#A',
        )!;
        final n = NodeConfig.fromJson(parsed.toJson()).copyWith(name: 'B');
        expect(n.toLink(), contains('hello=browser'));
        expect(
          buildConfig(n, split: SplitMode.rule),
          contains('hello=browser'),
        );
        final hopped = buildConfig(
          n.copyWith(hop: '443-444'),
          split: SplitMode.global,
        );
        expect('hello=browser'.allMatches(hopped), hasLength(2));
        expect(hopped, contains('active = "B~1"'));
        expect(hopped, contains('#B~2'));
        final fixed = buildConfig(n, split: SplitMode.rule, exitPort: 8443);
        expect(fixed, contains('@h:8443?'));
        expect(fixed, contains('hello=browser'));
        expect(fixed, contains('active = "B"'));
        expect(n.copyWith(server: 'old:443').browserHello, isFalse);
        expect(n.copyWith(look: '').toLink(), isNot(contains('hello=')));
      },
    );

    test('313 lets the transport select the prefix for legacy links', () {
      for (final kind in ['quic', 'tls', 'none']) {
        final n = NodeConfig.fromLink('tsubasa://pw@h:443?obfs=$kind')!;
        final cfg = buildConfig(n, split: SplitMode.rule);
        expect(cfg, contains('[obfs]\nenabled = ${kind != 'none'}'));
        expect(cfg, isNot(contains('prefix =')));
      }
    });

    test('json round-trips', () {
      const n = NodeConfig(
        name: 'n',
        server: 'h:1',
        password: 'p',
        tunAddr: '10.9.0.2/24',
        mtu: 1400,
        obfs: false,
        obfsPrefix: 'tls',
        paths: 2,
        hop: '1-2',
        fec: false,
      );
      final b = NodeConfig.fromJson(n.toJson());
      expect(b.toJson(), n.toJson());
    });
  });

  group('端口跳跃', () {
    test('hopRange parses 低-高 and rejects junk', () {
      const n = NodeConfig(
        name: 'n',
        server: '198.51.100.10:15300',
        password: 'p',
        hop: '15000-15999',
      );
      expect(n.hopRange, (15000, 15999));
      expect(n.serverAt(15555), '198.51.100.10:15555');

      const none = NodeConfig(name: 'n', server: 'h:1', password: 'p', hop: '');
      expect(none.hopRange, isNull);

      const bad = NodeConfig(
        name: 'n',
        server: 'h:1',
        password: 'p',
        hop: '15999-15000',
      );
      expect(bad.hopRange, isNull);
      expect(bad.serverAt(1234), 'h:1234');
    });

    test('exitList spreads the range; hopExitNames matches it', () {
      const n = NodeConfig(
        name: 'n',
        server: '198.51.100.10:15300',
        password: 'p',
        hop: '15000-15999',
      );
      final list = exitList(n, rng: Random(7));
      expect(list, hasLength(kHopSpread));
      final ports = list.map((e) => int.parse(e.$2.split(':').last)).toSet();
      expect(ports, hasLength(kHopSpread));
      for (final p in ports) {
        expect(p, inInclusiveRange(15000, 15999));
      }
      expect(list.first.$1, 'n~1');
      expect(hopExitNames(n), hasLength(kHopSpread));
      expect(hopExitNames(n).first, 'n~1');

      const plain = NodeConfig(name: 'n', server: 'h:15300', password: 'p');
      expect(exitList(plain), [('n', 'h:15300')]);
      expect(hopExitNames(plain), isEmpty);

      final one = buildConfig(n, split: SplitMode.rule, exitPort: 15123);
      expect(one, contains('exits = ["n=198.51.100.10:15123"]'));
      final spread = buildConfig(n, split: SplitMode.rule);
      expect(
        RegExp(r'exits = \["n~1=198\.51\.100\.10:\d+", ').hasMatch(spread),
        isTrue,
      );
      expect(one, contains('transport = "udp"'));
      expect(
        buildConfig(
          const NodeConfig(name: 'n', server: 'h:15300', password: 'p'),
          split: SplitMode.rule,
        ),
        contains('transport = "udp"'),
      );
    });
  });

  group('metrics', () {
    test('decodes the metrics snapshot', () {
      final s = StatsSnapshot.tryDecode('''{
        "rtt_ms": 42.5, "min_rtt_ms": 30, "btlbw_mbps": 80,
        "loss_pct": 0.5, "delivered": 1000, "recovered": 20,
        "bytes_up": 100, "bytes_down": 900,
        "secured": true, "max_wire": 1380,
        "hops": [{"hop": 1, "min_rtt_ms": 30, "loss_pct": 0.1, "btlbw_mbps": 60}]
      }''');
      expect(s, isNotNull);
      expect(s!.rttMs, 42.5);
      expect(s.recovered, 20);
      expect(s.maxWire, 1380);
      expect(s.hops, hasLength(1));
      expect(s.hops.first.minRttMs, 30);
      expect(s.transportChannel, 'UDP');
      expect(s.score, inInclusiveRange(0, 100));
    });

    test('empty or broken metrics decode to null', () {
      expect(StatsSnapshot.tryDecode(''), isNull);
      expect(StatsSnapshot.tryDecode('not json'), isNull);
    });
  });

  group('paths', () {
    test('decodes a multi-path control status', () {
      final ps = PathStat.listFromStatus('''{
        "active": "HK-Example", "version": "x",
        "paths": [
          {"id": 0, "active": true, "dead": false, "rtt_ms": 377, "sent": 9, "received": 50},
          {"id": 1, "active": false, "dead": false, "rtt_ms": 408, "loss": 0.021, "sent": 2, "received": 3}
        ]
      }''');
      expect(ps, hasLength(2));
      expect(ps.first.id, 0);
      expect(ps.first.active, isTrue);
      expect(ps.first.rttMs, 377);
      expect(ps.first.loss, isNull);
      expect(ps[1].active, isFalse);
      expect(ps[1].loss, closeTo(0.021, 1e-9));
    });

    test('single-path status has no paths array', () {
      expect(PathStat.listFromStatus('{"active":"a","stats":{}}'), isEmpty);
      expect(PathStat.listFromStatus('not json'), isEmpty);
    });
  });
}
