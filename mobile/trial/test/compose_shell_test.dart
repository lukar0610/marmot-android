import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yamabiko_trial/app_state.dart';
import 'package:yamabiko_trial/compose_shell.dart';
import 'package:yamabiko_trial/custom_rule_sets.dart';
import 'package:yamabiko_trial/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final state = AppState.instance;
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(ShellStyle.channel, null);
    debugDefaultTargetPlatformOverride = null;
    ShellStyle.sdk = 0;
    ShellStyle.liquidGlass = false;
    ShellStyle.current.value = 'classic';
    state.nodes = [];
    state.activeIndex = 0;
    state.conn = ConnState.stopped;
    state.subUrl = '';
    state.watchFlows = false;
    state.nameRules = [];
    state.traffic = null;
    state.customSets.sets = [];
  });

  test(
    'styles persist, the API gate and missing host have usable defaults',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      var api = 31;
      messenger.setMockMethodCallHandler(ShellStyle.channel, (call) async {
        expect(call.method, 'sdk');
        return api;
      });
      await ShellStyle.initialize(prefs);
      expect(ShellStyle.current.value, 'material');
      expect(ShellStyle.choices.keys, [
        'material',
        'color',
        'hyper',
        'classic',
      ]);
      for (final id in ShellStyle.choices.keys) {
        await ShellStyle.select(id);
        await ShellStyle.initialize(prefs);
        expect(ShellStyle.current.value, id);
      }
      await ShellStyle.select('color');
      api = 30;
      await ShellStyle.initialize(prefs);
      expect(ShellStyle.choices.containsKey('color'), isFalse);
      await ShellStyle.select('color');
      expect(ShellStyle.current.value, 'material');
      expect(prefs.getString('shellStyle'), 'color');
      messenger.setMockMethodCallHandler(ShellStyle.channel, null);
      await ShellStyle.initialize(prefs);
      expect(ShellStyle.current.value, 'classic');
    },
  );

  test('retired styles migrate and glass persists independently', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    messenger.setMockMethodCallHandler(ShellStyle.channel, (_) async => 33);
    for (final previous in ['mochi', 'gramophone', 'glass']) {
      await prefs.remove('composeLiquidGlass');
      await prefs.setString('shellStyle', previous);
      await ShellStyle.initialize(prefs);
      expect(ShellStyle.current.value, 'material');
      expect(prefs.getString('shellStyle'), 'material');
      expect(ShellStyle.liquidGlass, previous == 'glass');
    }
    await ShellStyle.select('hyper');
    await ShellStyle.initialize(prefs);
    expect(ShellStyle.liquidGlass, isTrue);
    await ShellStyle.setLiquidGlass(false);
    await ShellStyle.initialize(prefs);
    expect(ShellStyle.current.value, 'hyper');
    expect(ShellStyle.liquidGlass, isFalse);
  });

  testWidgets('native detail pages stay mounted and back restores the shell', (
    tester,
  ) async {
    final calls = <String>[];
    Map panel = {};
    messenger.setMockMethodCallHandler(ShellStyle.channel, (call) async {
      calls.add(call.method);
      if (call.method == 'render') panel = call.arguments as Map;
      return null;
    });
    Future<void> send(String method, [Object? arg]) async {
      final reply = Completer<void>();
      unawaited(
        messenger.handlePlatformMessage(
          ShellStyle.channel.name,
          const StandardMethodCodec().encodeMethodCall(MethodCall(method, arg)),
          (_) => reply.complete(),
        ),
      );
      await tester.pumpAndSettle();
      expect(reply.isCompleted, isTrue);
    }

    ShellStyle.sdk = 33;
    ShellStyle.current.value = 'hyper';
    state.subUrl = 'https://example.org/private-token';
    state.nodes = [
      const NodeConfig(
        name: 'Test',
        server: 'host.test:443',
        password: 'hidden-key',
      ),
    ];
    await tester.pumpWidget(
      const MaterialApp(home: ComposeShell(classic: Text('classic home'))),
    );
    await tester.pump();
    await send('liquidGlass', true);
    expect(panel['glass'], isTrue);
    await send('edit', (panel['nodes'] as List).first['id']);
    expect(panel['route'], 'edit');
    expect(panel['nodeDetails']['name'], 'Test');
    expect(panel.toString(), isNot(contains('hidden-key')));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(panel['route'], '');
    for (final page in [
      'import',
      'sub',
      'add',
      'logs',
      'apps',
      'hosts',
      'trafficApps',
      'hours',
      'savings',
      'candidates',
      'rules',
    ]) {
      await send('page', page);
      expect(panel['route'], page);
      expect(panel['style'], 'hyper');
      expect(panel['glass'], isTrue);
      expect(panel.toString(), isNot(contains('private-token')));
      await send('back');
      expect(panel['route'], '');
    }
    await send('page', 'import');
    await send('node.import', {'link': 'bad link', 'name': ''});
    expect(panel['route'], 'import');
    expect(state.nodes, hasLength(1));
    await send('node.import', {
      'link': 'tsubasa://sample-key@node.example:15300',
      'name': 'Imported',
    });
    expect(panel['route'], '');
    expect(state.nodes.last.name, 'Imported');
    expect(panel.toString(), isNot(contains('sample-key')));
    state.traffic = TrafficSnapshot.fromJson({
      'down': 1024,
      'hosts': [
        {'host': 'test.example', 'cn': true, 'down': 1024},
      ],
    });
    await send('page', 'candidates');
    expect((panel['trafficRanks'] as List).single.last, isFalse);
    await send('traffic.direct', 'stale.example');
    expect(state.nameRules, isEmpty);
    await send('traffic.direct', 'test.example');
    expect((panel['trafficRanks'] as List).single.last, isTrue);
    await send('traffic.direct', 'test.example');
    expect(state.nameRules.single.line, 'domain,test.example,direct');
    await send('back');
    state.customSets.sets = [
      CustomRuleSet(
        url: 'https://example.org/rules?token=private-token',
        name: 'Example',
        behavior: 'domain',
        verdict: 'direct',
        disabled: {for (var i = 0; i < 101; i++) 'suffix|host$i.example'},
      ),
    ];
    await send('page', 'rules');
    await send('rule.watch', true);
    expect(state.watchFlows, isTrue);
    await send('page', 'sets');
    await send('rule.watch', true);
    expect(state.watchFlows, isFalse);
    expect(panel.toString(), isNot(contains('private-token')));
    await send('rule.open', [(panel['ruleSets'] as List).single['id']]);
    expect(panel['route'], 'entries');
    expect(panel['entryPages'], 2);
    await send('rule.page', 1);
    expect(panel['entryKeys'], ['suffix|host100.example']);
    await send('rule.filter', 'HOST42.');
    expect(panel['entryPage'], 0);
    expect(panel['disabledKeys'], ['suffix|host42.example']);
    for (final expected in ['sets', 'rules', '']) {
      await send('back');
      expect(panel['route'], expected);
    }
    await send('rule.watch', true);
    expect(state.watchFlows, isFalse);
    expect(calls, isNot(contains('hide')));
    await ShellStyle.select('classic');
    await tester.pump();
    expect(calls.last, 'dispose');
    expect(find.text('classic home'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('hourly and daily bars match the selected ledger range', () {
    final traffic = TrafficSnapshot.fromJson({
      'hours': [
        {'hour': 3, 'up': 11, 'down': 7, 'direct_up': 3, 'direct_down': 2},
      ],
      'days': [
        for (var n = 1; n <= 9; n++)
          {'day': '2026-01-0$n', 'up': n, 'down': 5, 'direct_down': 4},
      ],
    });
    expect(ShellSnapshot.trafficBars(traffic, 1).single, ['03:00', 18, 5]);
    final week = ShellSnapshot.trafficBars(traffic, 7);
    expect(week, hasLength(7));
    expect(week.first, ['01-03', 8, 4]);
    expect(week.last, ['01-09', 14, 4]);
    expect(ShellSnapshot.trafficBars(traffic, 30), hasLength(9));
  });

  test(
    'stable row IDs, no secrets in the platform message, durable reorder',
    () async {
      final snapshot = ShellSnapshot();
      state.nodes = [
        for (var i = 0; i < 3; i++)
          NodeConfig(
            name: 'duplicate',
            server: 'host.test:15300',
            password: 'secret-$i',
          ),
      ];
      state.subUrl = 'https://example.org/subscription-token';
      state.activeIndex = 1;
      state.conn = ConnState.connected;
      final selected = state.activeNode;
      final before = snapshot.read(state);
      final encoded = const StandardMessageCodec().encodeMessage(before);
      final decoded = const StandardMessageCodec().decodeMessage(encoded);
      expect(decoded, equals(before));
      expect(jsonEncode(decoded), isNot(contains('secret-')));
      expect(jsonEncode(decoded), isNot(contains('subscription-token')));
      final rows = before['nodes'] as List;
      expect(rows.map((row) => row['id']).toSet(), hasLength(3));
      await state.moveNode(0, 2);
      expect(state.activeIndex, 0);
      await state.moveNode(2, 0);
      expect(state.activeIndex, 1);
      await state.moveNode(1, 2);
      await state.moveNode(-1, 1);
      await state.moveNode(0, 3);
      expect(state.activeNode, same(selected));
      expect(state.conn, ConnState.connected);
      expect(snapshot.read(state)['active'], before['active']);
      expect(prefs.getInt('active'), 2);
      final stored = jsonDecode(prefs.getString('nodes')!) as List;
      expect(stored.last, selected!.toJson());
      await state.removeNode(0);
      expect(state.activeNode, same(selected));
      expect(prefs.getInt('active'), 1);
    },
  );
}
