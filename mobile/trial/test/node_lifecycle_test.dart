import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yamabiko_trial/app_state.dart';
import 'package:yamabiko_trial/config.dart';
import 'package:yamabiko_trial/models.dart';
import 'package:yamabiko_trial/node_details.dart';
import 'package:yamabiko_trial/rule_details.dart';
import 'package:yamabiko_trial/subscription.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const a = NodeConfig(name: 'A', server: 'a.test:443', password: 'first');
  const b = NodeConfig(name: 'B', server: 'b.test:443', password: 'second');

  test('invalid ports and bad UTF-8 do not cancel a subscription', () {
    const text =
        'tsubasa://p@bad:65536\n'
        'tsubasa://%FF@bad:443\n'
        'tsubasa://p@bad:443?sni=%FF\n'
        'TSUBASA://p@good:65535#OK';
    for (final data in [text, base64Encode(utf8.encode(text))]) {
      expect(AppState.parseSubscriptionText(data).single.server, 'good:65535');
    }
  });

  test('special characters stay in a single quoted config value', () {
    final n = a.copyWith(
      name: 'A="quoted"',
      password: 'p"\\\r\n#x',
      look: 'quic',
      sni: 'x"y',
    );
    final cfg = buildConfig(n, split: SplitMode.rule);
    expect(cfg, contains(r'password = "p\"\\\r\n#x"'));
    expect(cfg, contains(r'exits = ["A＝\"quoted\"=a.test:443"]'));
    expect(cfg, contains(r'look-name = "x\"y"'));
    final hop = n.copyWith(hop: '1000-1001');
    expect(exitList(hop).map((e) => e.$1), hopExitNames(hop));
  });

  test(
    'a refresh preserves manual namesakes, order and selection after reload',
    () {
      final first = mergeSubscription(
        [a],
        0,
        [b, a.copyWith(server: 'feed.test:443')],
      );
      expect(first.nodes.map((n) => n.name), ['A', 'B', 'A (2)']);
      final saved = first.nodes
          .map((n) => NodeConfig.fromJson(n.toJson()))
          .toList();
      final refreshed = mergeSubscription(
        [saved[1], saved[2], saved[0]],
        1,
        [a.copyWith(server: 'updated.test:1234'), b],
      );
      expect(refreshed.nodes.map((n) => n.name), ['B', 'A (2)', 'A']);
      expect(refreshed.nodes[refreshed.active].server, 'updated.test:1234');
      expect(refreshed.nodes.last, same(saved[0]));
      final removed = mergeSubscription(refreshed.nodes, 2, [b]);
      expect(removed.nodes[removed.active], same(saved[0]));
      expect(removed.active, 1);
      expect(NodeConfig.fromLink(saved[2].toLink())!.subscriptionName, isNull);
    },
  );

  test('legacy duplicate labels are never guessed to be subscribed', () {
    final nodes = [a, a.copyWith(password: 'different'), b];
    migrateSubscriptionNames(nodes, ['A', 'B']);
    expect(nodes.map((n) => n.subscriptionName), [null, null, 'B']);
    expect(mergeSubscription(nodes, 1, [a]).nodes.take(2), nodes.take(2));
  });

  group('VPN session', () {
    const channel = MethodChannel('yamabiko_core');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final state = AppState.instance;
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      state.nodes = [];
      state.latency.clear();
      state.activeIndex = 0;
      state.split = SplitMode.rule;
      state.nameRules = [];
      state.lanes = {};
      state.batterySaver = false;
      state.perAppMode = 'off';
      state.perApp = [];
      state.themeMode = 'auto';
      state.palette = 'nozomi';
      state.trafficRangeDays = 1;
      state.traffic = null;
    });
    tearDown(() async {
      await state.stop();
      state.setForeground(true);
      messenger.setMockMethodCallHandler(channel, null);
    });

    test(
      'refresh, Compose edit and reload preserve ports and multiple SNI',
      () async {
        final original = a.copyWith(subscriptionName: 'A', ports: '80');
        final feed = AppState.parseSubscriptionText(
          'tsubasa://pw@a.test:443?ports=443%2C8443&look=quic'
          '&sni=one.example%2Ctwo.example#A',
        );
        state.nodes = mergeSubscription([original], 0, feed).nodes;
        final bridge = NodeDetailsBridge();
        final form = bridge.read(state, 'edit', 0)['nodeDetails'] as Map;
        expect(
          await bridge.handle(state, 'node.edit', {
            ...form,
            'name': 'Renamed',
            'password': '',
          }, 0),
          'back',
        );
        final prefs = await SharedPreferences.getInstance();
        final stored = NodeConfig.fromJson(
          jsonDecode(prefs.getString('nodes')!).single,
        );
        final shared = NodeConfig.fromLink(stored.toLink())!;
        expect(shared.name, 'Renamed');
        expect(shared.ports, '443,8443');
        expect(shared.sni, 'one.example,two.example');
        final cfg = buildConfig(stored, split: SplitMode.rule);
        expect(cfg, contains('look-name = "one.example,two.example"'));
        expect(cfg, contains('nodes = ["${stored.toLink()}"]'));
      },
    );

    test('Compose can clear the SNI on a 313.43 browser node', () async {
      final bridge = NodeDetailsBridge();
      final imported = await bridge.handle(state, 'node.import', {
        'link':
            'tsubasa://pw@a.test:443?transport=faketcp&look=tls'
            '&hello=browser&sni=site.example#A',
        'name': '',
      }, null);
      expect(imported, 'back');
      expect(state.nodes.single.sni, 'site.example');
      final edited = await bridge.handle(state, 'node.edit', {
        'name': 'A',
        'server': 'a.test:443',
        'password': '',
        'tun': '',
        'chrome': true,
        'obfs': 'none',
        'paths': 4,
        'hop': '',
        'sni': '',
      }, 0);
      expect(edited, 'back');
      final prefs = await SharedPreferences.getInstance();
      final stored = NodeConfig.fromJson(
        jsonDecode(prefs.getString('nodes')!).single,
      );
      expect(stored.sni, isEmpty);
      expect(stored.password, 'pw');
      expect(stored.browserHello, isTrue);
      expect(stored.look, 'quic');
      final cfg = buildConfig(stored, split: SplitMode.rule);
      expect(cfg, isNot(contains('site.example')));
      expect(cfg, isNot(contains('look-name')));
      expect(cfg, contains('hello=browser'));
    });

    test(
      'latency refresh bounds sockets and pauses the queue off screen',
      () async {
        final release = Completer<void>();
        final started = <String>[];
        var active = 0, peak = 0;
        state.nodes = [
          for (var i = 0; i < 1000; i++) a.copyWith(server: 'n$i.test:443'),
          a.copyWith(server: 'n1.test:443'),
        ];
        await IOOverrides.runZoned(
          () async {
            final first = state.probeLatencies();
            final refresh = state.probeLatencies();
            expect(refresh, same(first));
            expect(started, hasLength(16));
            state.setForeground(false);
            // Drop both an in-flight server and a queued one.
            await state.removeNode(0);
            await state.removeNode(998);
            release.complete();
            await Future<void>.delayed(Duration.zero);
            expect(active, 0);
            expect(started, hasLength(16));
            expect(state.latency, hasLength(15));
            expect(state.latency, isNot(contains('n0.test:443')));
            state.setForeground(true);
            await first;
            expect(peak, 16);
            expect(started, hasLength(999));
            expect(started.toSet(), hasLength(999));
            expect(started, isNot(contains('n999.test')));
            expect(state.latency, hasLength(998));
          },
          socketConnect:
              (host, port, {sourceAddress, sourcePort = 0, timeout}) async {
                started.add(host as String);
                active++;
                if (active > peak) peak = active;
                await release.future;
                active--;
                throw const SocketException('Connection refused');
              },
        );
      },
    );

    test('a first timeout is distinct from a node not yet measured', () async {
      state.nodes = [a];
      await IOOverrides.runZoned(
        state.probeLatencies,
        socketConnect:
            (host, port, {sourceAddress, sourcePort = 0, timeout}) async {
              throw const SocketException('Timed out');
            },
      );
      expect(state.latency, {a.server: null});
      await state.updateNode(0, b);
      expect(state.latency, isEmpty);
    });

    test(
      'appearance edits do not rewrite nodes, tile or legacy subscription',
      () async {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('tileAuthorized', true);
        await prefs.setString('tileConfig', 'unchanged');
        await prefs.setStringList('subNodes', ['A']);
        state.nodes = [a];
        state.setThemeMode('light');
        state.setPalette('yamabiko');
        state.setThemeMode('dark');
        await Future<void>.delayed(Duration.zero);
        await prefs.reload();
        expect(prefs.getString('theme'), 'dark');
        expect(prefs.getString('palette'), 'yamabiko');
        expect(prefs.getString('tileConfig'), 'unchanged');
        expect(prefs.getStringList('subNodes'), ['A']);
        expect(prefs.getKeys(), {
          'tileAuthorized',
          'tileConfig',
          'subNodes',
          'theme',
          'palette',
        });
      },
    );

    test(
      'legacy label and palette survive selective writes and reload',
      () async {
        final now = DateTime.now().millisecondsSinceEpoch;
        SharedPreferences.setMockInitialValues({
          'nodes': jsonEncode([a.toJson()]),
          'subNodes': ['A'],
          'palette': 'yamabiko',
          'ruleCheckedAt': now,
          'rulesPackCheckedAt': now,
          'updateCheckedAt': now,
        });
        messenger.setMockMethodCallHandler(channel, (_) async => null);
        final prefs = await SharedPreferences.getInstance();
        await state.load();
        expect(state.palette, 'nozomi');
        expect(state.activeNode!.subscriptionName, 'A');
        state.setThemeMode('dark');
        await Future<void>.delayed(Duration.zero);
        await prefs.reload();
        expect(prefs.getString('palette'), 'nozomi');
        expect(prefs.getBool('paletteNozomi'), isTrue);
        expect(prefs.getStringList('subNodes'), ['A']);
        await state.addNode(b);
        expect(prefs.containsKey('subNodes'), isFalse);
        await prefs.reload();
        await state.load();
        expect(state.nodes.map((n) => n.subscriptionName), ['A', null]);
        expect(state.themeMode, 'dark');
        expect(state.palette, 'nozomi');
      },
    );

    test(
      'edits during a save flush the final node, lane and tile together',
      () async {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('tileAuthorized', true);
        await state.addNode(a);
        await state.setLane('work', 'A');
        final adding = state.addNode(b);
        await Future<void>.value();
        state.setActive(1);
        state.setPerAppMode('allow');
        state.setPerApp(['app.one']);
        state.setPerApp(['app.two']);
        await state.updateNode(0, a.copyWith(name: 'renamed'));
        await adding;
        await prefs.reload();
        expect(prefs.getInt('active'), 1);
        expect(jsonDecode(prefs.getString('lanes')!), {'work': 'renamed'});
        expect(jsonDecode(prefs.getString('nodes')!)[0]['name'], 'renamed');
        expect(prefs.getStringList('perApp'), ['app.two']);
        final tile = jsonDecode(prefs.getString('tileConfig')!);
        expect(tile['mode'], 'allow');
        expect(tile['apps'], ['app.two']);
        expect(tile['toml'], contains('b.test:443'));
        expect(tile['toml'], contains('renamed'));
      },
    );

    test(
      'tile follows the selected node and routing; last deletion clears it',
      () async {
        final prefs = await SharedPreferences.getInstance();
        await state.addNode(a);
        expect(prefs.containsKey('tileConfig'), isFalse);
        await prefs.setBool('tileAuthorized', true);
        await state.addNode(b);
        Map snapshot() => jsonDecode(prefs.getString('tileConfig')!) as Map;
        expect(snapshot()['toml'], contains('a.test:443'));
        state.setActive(1);
        state.setPerAppMode('allow');
        state.setPerApp(['app.test']);
        await Future<void>.delayed(Duration.zero);
        expect(snapshot()['mode'], 'allow');
        expect(snapshot()['apps'], ['app.test']);
        expect(snapshot()['toml'], contains('b.test:443'));
        expect(snapshot()['toml'], isNot(contains('first')));
        await state.removeNode(1);
        expect(snapshot()['toml'], contains('a.test:443'));
        await state.removeNode(0);
        expect(prefs.containsKey('tileConfig'), isFalse);
      },
    );

    test(
      'an in-use node cannot be removed or switched while starting',
      () async {
        await state.addNode(a);
        await state.addNode(b);
        state.conn = ConnState.starting;
        state.setActive(1);
        await state.removeNode(0);
        expect(state.activeNode, same(a));
        state.conn = ConnState.connected;
        await state.removeNode(0);
        expect(state.nodes, [a, b]);
        await state.removeNode(1);
        expect(state.nodes, [a]);
      },
    );

    test('only custom lists opt in to exact DOMAIN matching on load', () async {
      final dir = await Directory.systemTemp.createTemp('custom-list-');
      addTearDown(() => dir.delete(recursive: true));
      final pack = File('${dir.path}/lists/apple.txt');
      await pack.create(recursive: true);
      await pack.writeAsString('DOMAIN,legacy.example\n');
      final file = File('${dir.path}/names.list');
      await file.writeAsString('DOMAIN,one.example\n');
      const url = 'https://example.test/names';
      final now = DateTime.now().millisecondsSinceEpoch;
      SharedPreferences.setMockInitialValues({
        'nodes': jsonEncode([a]),
        'nameRules': jsonEncode([NameRule('list', file.path, 'direct')]),
        'customRuleSets': jsonEncode([
          {'url': url, 'verdict': 'direct'},
        ]),
        'customRuleSetRefresh': now,
        'customRuleSetFiles': jsonEncode([
          {'url': url, 'path': file.path, 'verdict': 'direct', 'count': 1},
          // An orphaned cache record must not override the active set.
          {
            'url': '$url-old',
            'path': file.path,
            'verdict': 'block',
            'count': 1,
          },
        ]),
        'tileAuthorized': true,
        'ruleCheckedAt': now,
        'rulesPackCheckedAt': now,
        'updateCheckedAt': now,
      });
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => call.method == 'filesDir' ? dir.path : null,
      );
      await state.load();
      final entry = 'clash-list,${file.path},direct';
      expect(state.nameRules.map((r) => r.line), [
        'list,${pack.path},direct',
        entry,
      ]);
      expect(state.customSets.configLines(), [entry]);
      expect(NameRule.parse(entry)?.isList, isTrue);
      expect(NameRule.fromJson(state.nameRules.last.toJson())?.isList, isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(
        jsonDecode(prefs.getString('tileConfig')!)['toml'],
        contains(entry),
      );
    });

    test('a reserved lane name never enters a new VPN config', () async {
      await state.addNode(a);
      final bridge = RuleDetailsBridge();
      final error = await bridge.handle(state, 'rule.lane', [
        ' Ask ',
        'A',
        false,
      ]);
      expect(error, contains('保留'));
      expect(state.lanes, isEmpty);
    });

    test('legacy ask lane migrates with its rules and tile', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      SharedPreferences.setMockInitialValues({
        'nodes': jsonEncode([a, b]),
        'lanes': jsonEncode({'ask': 'B', 'ask-2': 'A'}),
        'nameRules': jsonEncode([NameRule('domain', 'test.example', 'ask')]),
        'tileAuthorized': true,
        'ruleCheckedAt': now,
        'rulesPackCheckedAt': now,
        'updateCheckedAt': now,
      });
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      await state.load();
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      expect(state.lanes, {'ask-3': 'B', 'ask-2': 'A'});
      expect(jsonDecode(prefs.getString('lanes')!), state.lanes);
      expect(
        jsonDecode(prefs.getString('nameRules')!).single['verdict'],
        'ask-3',
      );
      final config = jsonDecode(prefs.getString('tileConfig')!)['toml'];
      expect(config, contains('domain,test.example,ask-3'));
      expect(config, contains('ask-3 = "B"'));
    });

    test('lanes follow edits and cannot leave a dangling rule', () async {
      await state.addNode(a);
      await state.addNode(b);
      await state.setLane('work', 'A');
      expect(await state.moveLane('work', 'B'), isEmpty);
      await state.updateNode(1, b.copyWith(name: 'Office'));
      expect(state.lanes['work'], 'Office');
      await state.setNameRules([NameRule('domain', 'test.example', 'work')]);
      expect(await state.removeLane('work'), isNotNull);
      expect(state.lanes['work'], 'Office');
      await state.setNameRules([]);
      expect(await state.removeLane('work'), isNull);
      expect(state.lanes, isEmpty);
    });

    test('global mode saves lane choices without touching the VPN', () async {
      await state.addNode(a);
      await state.addNode(b);
      state.split = SplitMode.global;
      state.conn = ConnState.connected;
      await state.setLane('work', 'A');
      expect(await state.moveLane('work', 'B'), isEmpty);
      expect(state.lanes['work'], 'B');
      expect(state.conn, ConnState.connected);
    });

    String success(Map<String, Object?> body) =>
        jsonEncode({'status': 200, 'body': jsonEncode(body)});

    test('an empty allow-list never starts a catch-all VPN or tile', () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('tileAuthorized', true);
      await state.addNode(a);
      expect(prefs.containsKey('tileConfig'), isTrue);
      var starts = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'startVpn') {
          starts++;
          return true;
        }
        return null;
      });
      state.setPerAppMode('allow');
      state.setPerApp(['one.app']);
      state.setPerApp([]);
      await Future<void>.delayed(Duration.zero);
      await state.start();
      expect(starts, 0);
      expect(state.conn, ConnState.error);
      expect(state.lastError, contains('至少选择一个应用'));
      expect(prefs.containsKey('tileConfig'), isFalse);
      state.setPerAppMode('block');
      await Future<void>.delayed(Duration.zero);
      expect(prefs.containsKey('tileConfig'), isTrue);
      await state.start();
      expect(starts, 1);
    });

    test('routing edits during VPN consent apply once after startup', () async {
      final configs = <String>[];
      final consent = Completer<bool>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'startVpn') {
          configs.add(call.arguments['config'] as String);
          return configs.length == 1 ? consent.future : true;
        }
        if (call.method == 'vpnActive' || call.method == 'tunnelRunning') {
          return true;
        }
        return null;
      });
      await state.addNode(a);
      final opening = state.start();
      await Future<void>.delayed(Duration.zero);
      expect(configs.single, contains('china-direct = true'));
      state.setSplit(SplitMode.global);
      state.setBatterySaver(true);
      await Future<void>.delayed(Duration.zero);
      expect(configs, hasLength(1));
      consent.complete(true);
      await opening;
      expect(configs, hasLength(2));
      expect(configs.last, contains('china-direct = false'));
      expect(configs.last, contains('lookup = false'));
      expect(state.isConnected, isTrue);
    });

    test(
      'late start waits for foreground, then publishes one full sample',
      () async {
        final starting = Completer<bool>();
        final calls = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'startVpn':
              return starting.future;
            case 'tunnelRunning':
            case 'vpnActive':
              return true;
            case 'tunnelControl':
              final target = call.arguments['target'] as String;
              calls.add(target);
              if (target == '/status') {
                return success({
                  'active': 'one',
                  'stats': {'bytes_up': 17, 'bytes_down': 86},
                  'paths': [
                    {'id': 2},
                  ],
                });
              }
              return success({'hours': [], 'down': 44});
          }
          return null;
        });
        await state.addNode(a);
        final opening = state.start();
        await Future<void>.delayed(Duration.zero);
        state.setForeground(false);
        starting.complete(true);
        await opening;
        state.setTrafficRangeDays(7);
        await Future<void>.delayed(Duration.zero);
        expect(calls, isEmpty);
        expect(state.isConnected, isTrue);
        var published = 0;
        void count() => published++;
        state.addListener(count);
        try {
          state.setForeground(true);
          await Future<void>.delayed(Duration.zero);
          expect(calls, ['/status', '/traffic?days=7', '/names']);
          expect(published, 1);
          expect(state.totalBytesDown, 86);
          expect(state.paths.single.id, 2);
          expect(state.traffic?.down, 44);
          state.setForeground(false);
          state.setForeground(true);
          await Future<void>.delayed(Duration.zero);
          expect(calls.where((c) => c == '/traffic?days=7'), hasLength(2));
          expect(published, 2);
        } finally {
          state.removeListener(count);
        }
      },
    );

    test(
      'same-span ledger calls coalesce, old replies cannot race resume',
      () async {
        final requests = <Completer<String>>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'tunnelRunning':
            case 'vpnActive':
              return true;
            case 'tunnelControl':
              if (call.arguments['target'] == '/traffic?days=7') {
                final reply = Completer<String>();
                requests.add(reply);
                return reply.future;
              }
              return success({});
          }
          return null;
        });
        state.conn = ConnState.connected;
        state.setTrafficRangeDays(7);
        state.traffic = null;
        state.setTrafficRangeDays(30);
        state.setTrafficRangeDays(7);
        await Future<void>.delayed(Duration.zero);
        expect(requests, hasLength(1));
        state.setForeground(false);
        state.setForeground(true);
        await Future<void>.delayed(Duration.zero);
        expect(requests, hasLength(2));
        requests.first.complete(success({'hours': [], 'down': 100}));
        await Future<void>.delayed(Duration.zero);
        expect(state.traffic, isNull);
        state.setTrafficRangeDays(1);
        state.setTrafficRangeDays(7);
        await Future<void>.delayed(Duration.zero);
        expect(requests, hasLength(2));
        requests.last.complete(success({'hours': [], 'down': 200}));
        await Future<void>.delayed(Duration.zero);
        expect(state.traffic?.down, 200);
      },
    );

    test('a failed adapter reports its cause while the core drains', () async {
      const reason = 'VPN 读取中断：TUN EOF';
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'startVpn':
          case 'tunnelRunning':
            return true;
          case 'vpnActive':
            return false;
          case 'lastError':
            return reason;
          default:
            return null;
        }
      });
      await state.addNode(a);
      await state.start();
      await Future<void>.delayed(Duration.zero);
      expect(state.conn, ConnState.error);
      expect(state.lastError, reason);
    });

    test('a late stopped poll cannot stop the replacement VPN', () async {
      final old = Completer<bool>();
      var polls = 0;
      var stops = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'startVpn':
          case 'vpnActive':
            return true;
          case 'stopVpn':
            stops++;
            return true;
          case 'tunnelRunning':
            if (++polls == 1) return old.future;
            return true;
          default:
            return null;
        }
      });
      await state.addNode(a);
      await state.start();
      await Future<void>.delayed(Duration.zero);
      expect(polls, 1);
      await state.restart();
      await Future<void>.delayed(Duration.zero);
      expect(polls, 2);
      final before = stops;
      old.complete(false);
      await Future<void>.delayed(Duration.zero);
      expect(stops, before);
      expect(state.conn, ConnState.connected);
    });
  });
}
