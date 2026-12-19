import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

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
    await tester.scrollUntilVisible(find.text('31'), 100, scrollable: find.byType(Scrollable).first);
    expect(find.text('31'), findsOneWidget, reason: 'review #20: the whole month, not up to today’s week');
    expect(find.text('Learned that day'), findsOneWidget, reason: 'a legend for the colors');
    expect(find.text('Today'), findsOneWidget);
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

  testWidgets('nothing hides under the bottom action on a short phone browser', (tester) async {
    final late = {
      'streak': jsonEncode({
        'days': ['2026-12-29', '2026-12-30', '2026-12-31'],
        'totals': {},
        'pending': [],
        'best': 0,
      }),
    };
    await pumpApp(tester, location: '/streak', now: DateTime(2026, 12, 31, 21), prefs: late);
    tester.view.physicalSize = const Size(393 * 3, 659 * 3);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('31'), 100, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    final day = tester.getRect(find.text('31'));
    final button = tester.getRect(find.text('Share my streak'));
    expect(day.bottom, lessThanOrEqualTo(button.top), reason: 'the action comes after the calendar, not over it');
  });

  for (final size in const [Size(393, 659), Size(375, 667), Size(320, 568)]) {
    for (final light in [false, true]) {
      testWidgets('the main action is in view without scrolling (${size.width.toInt()}x${size.height.toInt()}, ${light ? 'light' : 'dark'})', (tester) async {
        for (final streak in [true, false]) {
          await pumpApp(tester, location: '/streak', now: now, prefs: streak ? prefs : const {}, light: light);
          tester.view.physicalSize = size * 3;
          tester.view.devicePixelRatio = 3;
          await tester.pumpAndSettle();
          final label = streak ? 'Share my streak' : 'Watch a video';
          final button = tester.getRect(find.byKey(const ValueKey('streak-action')));
          expect(find.text(label), findsOneWidget);
          expect(button.bottom, lessThanOrEqualTo(size.height), reason: '$label is pinned at the bottom');
          expect(button.top, greaterThan(size.height - 100));
          expect(tester.takeException(), isNull);
        }
      });
    }
  }

  testWidgets('no streak: no share button, a way to start one', (tester) async {
    await pumpApp(tester, location: '/streak', now: now);
    expect(tester.widget<Text>(find.byKey(const ValueKey('streak-count'))).data, '0');
    expect(find.text('Share my streak'), findsNothing);
    await tester.tap(find.text('Watch a video'));
    await tester.pumpAndSettle();
    expect(find.text('route:home'), findsOneWidget);
  });

  testWidgets('Share my streak opens the streak story card', (tester) async {
    await pumpApp(tester, location: '/streak', now: now, prefs: prefs);
    await tester.tap(find.text('Share my streak'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('share-card-link')), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const ValueKey('share-card-link'))).data, 'solotube-preview.web.app/home');
    expect(find.text('Best: 4 days'), findsOneWidget);
    expect(find.text('Learning English with real YouTube videos'), findsOneWidget);
  });
}
