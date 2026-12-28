import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yamabiko_trial/app_state.dart';
import 'package:yamabiko_trial/config.dart';
import 'package:yamabiko_trial/models.dart';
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
      state.activeIndex = 0;
      state.split = SplitMode.rule;
      state.nameRules = [];
      state.lanes = {};
      state.perAppMode = 'off';
      state.perApp = [];
    });
    tearDown(() async {
      await state.stop();
      messenger.setMockMethodCallHandler(channel, null);
    });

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
