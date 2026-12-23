import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yamabiko_trial/app_state.dart';
import 'package:yamabiko_trial/compose_shell.dart';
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
    ShellStyle.current.value = 'classic';
    state.nodes = [];
    state.activeIndex = 0;
    state.conn = ConnState.stopped;
    state.subUrl = '';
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
        'mochi',
        'glass',
        'gramophone',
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

  testWidgets('detail routes hide the shell and restore it after pop', (
    tester,
  ) async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(ShellStyle.channel, (call) async {
      calls.add(call.method);
      return null;
    });
    ShellStyle.sdk = 33;
    ShellStyle.current.value = 'mochi';
    await tester.pumpWidget(
      const MaterialApp(home: ComposeShell(classic: Text('classic home'))),
    );
    await tester.pump();
    expect(calls, ['render']);
    final reply = Completer<void>();
    unawaited(
      messenger.handlePlatformMessage(
        ShellStyle.channel.name,
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('page', 'import'),
        ),
        (_) => reply.complete(),
      ),
    );
    await tester.pumpAndSettle();
    expect(calls.last, 'hide');
    expect(find.text('导入节点'), findsOneWidget);
    state.setTrafficRangeDays(7);
    await tester.pump();
    expect(calls.last, 'hide');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(reply.isCompleted, isTrue);
    expect(calls.last, 'render');
    expect(ShellStyle.current.value, 'mochi');
    state.setTrafficRangeDays(1);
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
