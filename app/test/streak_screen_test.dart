import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/features/streak/streak_screen.dart';

import 'support/harness.dart';

Finder cell(String label) => find.byWidgetPredicate((w) => w is Semantics && w.properties.label == label);

void main() {
  final now = DateTime(2026, 12, 18, 21);
  final prefs = {
    'streak': jsonEncode({
      'days': ['2026-11-20', '2026-11-21', '2026-11-22', '2026-11-23', '2026-12-01', '2026-12-02', '2026-12-16', '2026-12-17', '2026-12-18'],
      'totals': {},
      'pending': [],
      'best': 0,
    }),
  };

  testWidgets('streak, best, this month and the calendar', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpApp(tester, location: '/streak', now: now, prefs: prefs);
    expect(find.text('Your streak'), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const ValueKey('streak-count'))).data, '3');
    expect(find.text('day streak'), findsOneWidget);
    expect(find.text('4 days'), findsOneWidget); // best: Nov 20-23
    expect(find.text('5 of 18 days'), findsOneWidget);
    expect(find.text('December'), findsOneWidget);
    expect(find.text('31'), findsOneWidget);
    expect(cell('December 18, active, today'), findsOneWidget);
    expect(cell('December 17, active'), findsOneWidget);
    expect(cell('December 3'), findsOneWidget);
    expect(find.text('Share my streak'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('a streak from yesterday is still alive in the morning', (tester) async {
    await pumpApp(tester, location: '/streak', now: DateTime(2026, 12, 19, 7), prefs: prefs);
    expect(tester.widget<Text>(find.byKey(const ValueKey('streak-count'))).data, '3');
    expect(find.text('Watch a video or review your words today to keep it going.'), findsOneWidget);
  });

  test('share text', () {
    expect(streakShareText(7), contains('7-day streak'));
    expect(streakShareText(7), contains('https://'));
    expect(streakShareText(0), isNot(contains('streak')));
  });
}
