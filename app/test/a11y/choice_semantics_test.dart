import 'dart:ui' show CheckedState;

import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/features/home/home_screen.dart';
import 'package:solo_tube/features/onboarding/level_screen.dart';
import 'package:solo_tube/features/onboarding/topics_screen.dart';
import 'package:solo_tube/features/seasonal/seasonal_controller.dart';
import 'package:solo_tube/theme/app_theme.dart';

import '../support/fakes.dart';
import '../support/harness.dart';

/// Review #12: choice controls tell screen readers whether they are chosen
/// (checked state: aria-checked on the web), not only by colour.
void main() {
  Future<void> pumpScreen(WidgetTester tester, Widget screen, {Map<String, Object> prefs = const {}}) async {
    await tester.runAsync(loadFonts);
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues(prefs);
    final local = LocalStore(await SharedPreferences.getInstance());
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localStoreProvider.overrideWithValue(local),
          authServiceProvider.overrideWithValue(FakeAuth()),
          repositoryProvider.overrideWithValue(FakeRepo()),
          seasonalPreviewProvider.overrideWithValue('none'),
        ],
        child: MaterialApp(theme: buildTheme(Brightness.dark), home: screen),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }

  SemanticsData data(WidgetTester tester, Finder f) => tester.getSemantics(f).getSemanticsData();

  void expectChoice(SemanticsData d, {required bool chosen, bool group = true}) {
    expect(d.flagsCollection.isChecked, chosen ? CheckedState.isTrue : CheckedState.isFalse);
    expect(d.flagsCollection.isInMutuallyExclusiveGroup, group);
    expect(d.hasAction(SemanticsAction.tap), isTrue);
  }

  testWidgets('level buttons: one of a group, the chosen one checked', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpScreen(tester, const LevelScreen(), prefs: {'level': 3.0});
    expectChoice(data(tester, find.ancestor(of: find.text('3'), matching: find.byType(InkWell)).first), chosen: true);
    expectChoice(data(tester, find.ancestor(of: find.text('4'), matching: find.byType(InkWell)).first), chosen: false);
    handle.dispose();
  });

  testWidgets('topic cards: several can be checked', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpScreen(tester, const TopicsScreen());
    final first = find.ancestor(of: find.text('Business & Startup'), matching: find.byType(InkWell)).first;
    expectChoice(data(tester, first), chosen: false, group: false);
    await tester.tap(first);
    await tester.pump(const Duration(milliseconds: 300));
    expectChoice(data(tester, first), chosen: true, group: false);
    handle.dispose();
  });

  testWidgets('Home tabs: the open tab is checked', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpScreen(tester, const HomeScreen());
    expectChoice(data(tester, find.text('For You')), chosen: true);
    expectChoice(data(tester, find.text('Following')), chosen: false);
    handle.dispose();
  });

  testWidgets('My words: filters checked, rows are buttons with a Delete action', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpApp(tester, words: [word('commute'), word('grind')]);
    expectChoice(data(tester, find.text('All 2')), chosen: true);
    final row = data(tester, find.textContaining('commute', findRichText: true).first);
    expect(row.flagsCollection.isButton, isTrue);
    expect(row.hasAction(SemanticsAction.tap), isTrue);
    expect(row.customSemanticsActionIds, isNotEmpty, reason: 'Delete without swiping');
    handle.dispose();
  });
}
