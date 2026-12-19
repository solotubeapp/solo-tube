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
}
