import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yamabiko_trial/app_state.dart';
import 'package:yamabiko_trial/custom_rule_sets.dart';
import 'package:yamabiko_trial/custom_rule_sets_page.dart';
import 'package:yamabiko_trial/models.dart';
import 'package:yamabiko_trial/widgets.dart';

void main() {
  testWidgets('the split control shows the mode it was switched to', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    AppState.instance.split = SplitMode.rule;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: AppState.instance,
            builder: (context, _) => const SplitControl(),
          ),
        ),
      ),
    );
    SegmentedControl<SplitMode> sc() =>
        tester.widget<SegmentedControl<SplitMode>>(
          find.byType(SegmentedControl<SplitMode>),
        );
    expect(sc().value, SplitMode.rule);

    await tester.tap(find.text('全局模式'));
    await tester.pump();
    expect(AppState.instance.split, SplitMode.global);
    expect(
      sc().value,
      SplitMode.global,
      reason: 'the control still shows the old mode after the switch',
    );
  });

  testWidgets('last disabled entry is still searchable and editable', (
    tester,
  ) async {
    final store =
        CustomRuleSetStore(format: RuleFormat.clash, filesDir: () async => '')
          ..sets = const [
            CustomRuleSet(
              name: 'test',
              url: 'https://example.test/rules',
              behavior: 'domain',
              verdict: 'proxy',
              disabled: {'exact|one.test', 'suffix|two.test'},
            ),
          ];
    await tester.pumpWidget(
      MaterialApp(home: CustomRuleEntriesPage(store: store, index: 0)),
    );
    await tester.enterText(find.byType(TextField), 'ONE');
    await tester.pump();
    expect(find.text('one.test'), findsOneWidget);
    expect(find.text('two.test'), findsNothing);
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isFalse,
    );
    await tester.tap(find.text('one.test'));
    await tester.pumpAndSettle();
    expect(find.textContaining('重新下载'), findsOneWidget);
    expect(store.sets.single.disabled, contains('exact|one.test'));
  });
}
