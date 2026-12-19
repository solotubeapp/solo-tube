import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fakes.dart';
import 'support/harness.dart';

/// Review #25: nothing important is cut off with "…" on a 320 pt wide phone.
void main() {
  final now = DateTime(2026, 12, 18, 10);

  Future<void> narrow(WidgetTester tester) async {
    tester.view.physicalSize = const Size(320 * 3, 568 * 3);
    await tester.pumpAndSettle();
  }

  void expectWhole(WidgetTester tester, Finder text) {
    expect(text, findsOneWidget);
    expect(tester.renderObject<RenderParagraph>(text).didExceedMaxLines, isFalse, reason: '${tester.widget<Text>(text).data} is cut off');
  }

  for (final light in [false, true]) {
    testWidgets('My words: the flashcards button fits (${light ? 'light' : 'dark'})', (tester) async {
      await pumpApp(tester, words: [word('commute')], now: now, light: light);
      await narrow(tester);
      expectWhole(tester, find.text('Flashcards'));
      expectWhole(tester, find.text('Dictation'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('My words at 130% text on a 360 dp phone: no cut button labels (round 4 #11, ${light ? 'light' : 'dark'})', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpApp(tester, words: [word('commute')], now: now, light: light);
      tester.view.physicalSize = const Size(360 * 3, 640 * 3);
      await tester.pumpAndSettle();
      expectWhole(tester, find.text('Flashcards'));
      expectWhole(tester, find.text('Dictation'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('Profile: the level line and the stat labels fit (${light ? 'light' : 'dark'})', (tester) async {
      await pumpApp(tester, location: '/profile', words: [word('commute')], now: now, light: light, prefs: {'onboarded': true, 'level': 3.0});
      await narrow(tester);
      expectWhole(tester, find.text('A2 Elementary · Free plan'));
      final label = find.text('Words saved');
      expect(label, findsOneWidget);
      expect(tester.getRect(label).right, lessThanOrEqualTo(320));
      expect(tester.takeException(), isNull);
    });
  }

  group('130% text on a 320 dp phone (Galaxy S9+): QA round 5 Android L2', () {
    Future<void> big(WidgetTester tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    }

    Future<void> s9(WidgetTester tester) async {
      tester.view.physicalSize = const Size(320 * 3, 658 * 3);
      await tester.pumpAndSettle();
    }

    for (final light in [false, true]) {
      testWidgets('My words: Flashcards and Dictation whole (${light ? 'light' : 'dark'})', (tester) async {
        await big(tester);
        await pumpApp(tester, words: [word('commute')], now: now, light: light);
        await s9(tester);
        expectWhole(tester, find.text('Flashcards'));
        expectWhole(tester, find.text('Dictation'));
        expect(tester.takeException(), isNull);
      });

      testWidgets('Profile: the level line whole, the chart title clear of its range (${light ? 'light' : 'dark'})', (tester) async {
        await big(tester);
        await pumpApp(tester, location: '/profile', now: now, light: light, prefs: {'onboarded': true, 'level': 5.0});
        await s9(tester);
        expectWhole(tester, find.text('B1 Intermediate · Free plan'));
        await tester.scrollUntilVisible(find.text('Minutes watched'), 200, scrollable: find.byType(Scrollable).first);
        await tester.pumpAndSettle();
        final title = tester.getRect(find.text('Minutes watched'));
        final range = tester.getRect(find.text('Last 7 days'));
        expect(title.overlaps(range), isFalse, reason: '"Minutes watched" runs into "Last 7 days"');
        expectWhole(tester, find.text('Minutes watched'));
        // The empty chart's note stays clear of the weekday labels.
        final note = find.textContaining('Nothing yet');
        expect(note, findsOneWidget);
        await tester.scrollUntilVisible(note, 200, scrollable: find.byType(Scrollable).first);
        await tester.pumpAndSettle();
        final noteRect = tester.getRect(note);
        for (final day in ['M', 'W', 'F']) {
          for (final label in find.text(day).evaluate()) {
            final r = tester.getRect(find.byWidget(label.widget));
            expect(noteRect.overlaps(r), isFalse, reason: 'the note covers "$day"');
          }
        }
        expect(tester.takeException(), isNull);
      });

      testWidgets('Flashcards: the answer pills fit (${light ? 'light' : 'dark'})', (tester) async {
        await big(tester);
        await pumpApp(tester, location: '/flashcards', words: [word('commute'), word('budget')], now: now, light: light);
        await s9(tester);
        for (final label in ['Study again', 'Got it']) {
          final pill = find.byKey(ValueKey('answer-$label'));
          expect(pill, findsOneWidget);
          final r = tester.getRect(pill);
          expect(r.left, greaterThanOrEqualTo(0), reason: label);
          expect(r.right, lessThanOrEqualTo(320), reason: label);
          expectWhole(tester, find.descendant(of: pill, matching: find.text(label)));
        }
        expect(tester.takeException(), isNull);
      });
    }
  });
}
