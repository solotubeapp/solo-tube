import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/core/words.dart';

import 'support/fakes.dart';
import 'support/harness.dart';

void main() {
  final now = DateTime(2026, 12, 18, 9);

  testWidgets('Profile shows the streak and saved words; tiles open Streak and Words', (tester) async {
    await pumpApp(
      tester,
      location: '/profile',
      now: now,
      words: [word('commute'), word('grind')],
      prefs: {
        'onboarded': true,
        'streak': jsonEncode({
          'days': ['2026-12-17', '2026-12-18'],
        }),
      },
    );
    expect(find.text('2 days'), findsOneWidget);
    expect(find.text('Streak'), findsOneWidget);
    expect(find.text('Words saved'), findsOneWidget);
    await tester.tap(find.text('Streak'));
    await tester.pumpAndSettle();
    expect(find.text('Your streak'), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Words saved'));
    await tester.pumpAndSettle();
    expect(find.text('My words'), findsOneWidget);
  });

  testWidgets('Settings > Learning > Flashcard front side is saved on the device and the account', (tester) async {
    final h = await pumpApp(tester, location: '/profile', now: now, syncs: true, prefs: {'onboarded': true});
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Flashcard front side'), findsOneWidget);
    expect(find.text('English'), findsOneWidget);
    await tester.ensureVisible(find.text('Flashcard front side'));
    await tester.tap(find.text('Flashcard front side'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tiếng Việt meaning'));
    await tester.pumpAndSettle();
    expect(h.container.read(flashcardFrontProvider), FlashcardFront.native);
    expect(h.local.settings['flashcard_front'], 'native');
    expect(h.repo.calls, contains('settings {flashcard_front: native}'));
    expect(find.descendant(of: find.widgetWithText(ListTile, 'Flashcard front side'), matching: find.text('Tiếng Việt')), findsOneWidget);
  });
}
