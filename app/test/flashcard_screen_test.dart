import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/core/entitlements.dart';
import 'package:solo_tube/core/streak.dart';
import 'package:solo_tube/core/words.dart';
import 'package:solo_tube/features/flashcards/flashcard_screen.dart';
import 'package:solo_tube/models/fsrs.dart';
import 'package:solo_tube/models/models.dart';

import 'support/fakes.dart';
import 'support/harness.dart';

final now = DateTime(2026, 12, 18, 10);

List<SavedWord> due3() => [
  word('commute', meaning: 'quãng đường đi làm hằng ngày', sentence: 'My daily commute costs more than my lunch.', card: reviewCard(now, inDays: -0.5)),
  word('grind', meaning: 'xay (cà phê)', pos: 'verb', card: reviewCard(now, inDays: -0.3)),
  word('punctual', meaning: 'đúng giờ', pos: 'adjective', card: reviewCard(now, inDays: -0.1)),
];

Finder get card => find.bySemanticsLabel('Flashcard, tap to flip');

Future<void> swipe(WidgetTester tester, double dx) async {
  await tester.drag(find.text('Tap to flip').first, Offset(dx, 0));
  await tester.pumpAndSettle();
}

String counter(WidgetTester tester, String label) =>
    tester.widget<Text>(find.descendant(of: find.byKey(ValueKey('count-$label')), matching: find.byType(Text)).last).data!;

void main() {
  testWidgets('front shows the word; tap flips to the meaning and the saved sentence', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpApp(tester, location: '/flashcards', now: now, words: due3());
    expect(find.text('1 of 3'), findsOneWidget);
    expect(find.text('commute'), findsOneWidget);
    expect(find.text('/commute/'), findsOneWidget);
    expect(find.text('← Swipe left: study again · Swipe right: got it →'), findsOneWidget);
    expect(find.text('quãng đường đi làm hằng ngày'), findsNothing);

    await tester.tap(find.text('Tap to flip').last);
    await tester.pumpAndSettle();
    expect(find.text('quãng đường đi làm hằng ngày'), findsOneWidget);
    expect(find.text('commute · noun'), findsOneWidget);
    expect(find.textContaining('My daily commute costs more', findRichText: true), findsOneWidget);
    expect(find.textContaining('In the video'), findsNothing);
    expect(find.textContaining('IN THE VIDEO'), findsNothing);

    await tester.tap(find.text('Tap to flip').last);
    await tester.pumpAndSettle();
    expect(find.text('quãng đường đi làm hằng ngày'), findsNothing);
    handle.dispose();
  });

  testWidgets('swipe right = Got it, left = Study again (comes back), undo, summary', (tester) async {
    final handle = tester.ensureSemantics();
    final h = await pumpApp(tester, now: now, words: due3());
    await tester.tap(find.text('Review flashcards'));
    await tester.pumpAndSettle();

    // A short drag springs back without answering.
    await swipe(tester, 40);
    expect(find.text('1 of 3'), findsOneWidget);
    expect(counter(tester, 'Got it'), '0');

    await swipe(tester, 300);
    expect(counter(tester, 'Got it'), '1');
    expect(find.text('2 of 3'), findsOneWidget);
    expect(h.words.firstWhere((w) => w.key == 'commute').flashcard.lastReview, now.toUtc());

    await swipe(tester, -300); // grind: study again
    expect(counter(tester, 'Study again'), '1');
    expect(find.text('3 of 4'), findsOneWidget, reason: 'the counter moves on; grind comes back, one more card');
    expect(find.text('punctual'), findsOneWidget);
    expect(h.words.firstWhere((w) => w.key == 'grind').flashcard.state, CardState.relearning);

    // Undo the last swipe: grind is back on top, counter and card restored.
    await tester.tap(find.byTooltip('Undo last card'));
    await tester.pumpAndSettle();
    expect(find.text('grind'), findsOneWidget);
    expect(counter(tester, 'Study again'), '0');
    expect(find.text('2 of 3'), findsOneWidget);
    expect(h.words.firstWhere((w) => w.key == 'grind').flashcard.state, CardState.review);

    await swipe(tester, -300); // grind: study again
    await swipe(tester, 300); // punctual: got it
    expect(find.text('grind'), findsOneWidget); // failed card came back in the same session
    expect(find.text('4 of 4'), findsOneWidget);
    await swipe(tester, 300);

    expect(find.text('Session complete'), findsOneWidget);
    expect(find.text('You reviewed 3 words. 1 day streak, keep it going!'), findsOneWidget);
    expect(h.container.read(streakProvider).days, {'2026-12-18'});
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('My words'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('the last answer can be undone from the summary (QA round 4 #14)', (tester) async {
    final h = await pumpApp(tester, location: '/flashcards', now: now, words: [due3().first]);
    await swipe(tester, -300); // commute: study again (comes back)
    await swipe(tester, 300); // got it the second time
    expect(find.text('Session complete'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('summary-undo')));
    await tester.pumpAndSettle();
    expect(find.text('Session complete'), findsNothing);
    expect(find.text('commute'), findsOneWidget, reason: 'the last card is back');
    expect(counter(tester, 'Got it'), '0');
    expect(h.words.single.flashcard.state, CardState.relearning, reason: 'its review is taken back too');
  });

  testWidgets('the answer pills sit inside the screen (QA round 4 #14)', (tester) async {
    await pumpApp(tester, location: '/flashcards', now: now, words: due3());
    final again = tester.getRect(find.byKey(const ValueKey('count-Study again')));
    final got = tester.getRect(find.byKey(const ValueKey('count-Got it')));
    expect(again.left, greaterThanOrEqualTo(16));
    expect(got.right, lessThanOrEqualTo(390 - 16));
  });

  testWidgets('speaker reads the word', (tester) async {
    final h = await pumpApp(tester, location: '/flashcards', now: now, words: due3());
    await tester.tap(find.byTooltip('Play pronunciation'));
    expect(h.pronouncer.spoken, ['commute']);
  });

  testWidgets('Watch this moment: Free sees Premium, Premium jumps to the video', (tester) async {
    final h = await pumpApp(tester, location: '/flashcards', now: now, words: due3());
    expect(find.byKey(const ValueKey('watch-moment-pro')), findsOneWidget, reason: 'the feature badge');
    expect(find.descendant(of: find.byKey(const ValueKey('watch-moment-pro')), matching: find.text('PREMIUM')), findsOneWidget, reason: 'review #17: never "PRO"');
    expect(
      tester.widget<Semantics>(find.ancestor(of: find.byKey(const ValueKey('watch-moment-pro')), matching: find.byType(Semantics)).first).properties.label,
      'Premium feature',
    );
    await tester.tap(find.text('Watch this moment'));
    await tester.pumpAndSettle();
    expect(find.text('Understand every word you hear'), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('premium-highlight')), matching: find.textContaining('clip flashcards')), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();

    await h.container.read(entitlementProvider.notifier).setDevPremium(true);
    await tester.pump();
    expect(find.byKey(const ValueKey('watch-moment-pro')), findsNothing, reason: 'unlocked: no badge');
    await tester.tap(find.text('Watch this moment'));
    await tester.pumpAndSettle();
    expect(find.text('route:watch vid00000001 t=12.0'), findsOneWidget);
  });

  testWidgets('front side setting: meaning first', (tester) async {
    await pumpApp(tester, location: '/flashcards', now: now, words: due3(), prefs: {'settings': '{"flashcard_front":"native"}'});
    expect(find.text('quãng đường đi làm hằng ngày'), findsOneWidget);
    expect(find.text('commute'), findsNothing);
    await tester.tap(find.text('Tap to flip').last);
    await tester.pumpAndSettle();
    expect(find.text('commute'), findsOneWidget);
  });

  testWidgets('keyboard: arrows answer, space flips', (tester) async {
    await pumpApp(tester, location: '/flashcards', now: now, words: due3());
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(find.text('quãng đường đi làm hằng ngày'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.text('2 of 3'), findsOneWidget);
  });

  testWidgets('nothing due: a practice round of upcoming words', (tester) async {
    await pumpApp(
      tester,
      location: '/flashcards',
      now: now,
      words: [word('later', card: reviewCard(now, inDays: 4))],
    );
    expect(find.text('1 of 1 · practice'), findsOneWidget);
  });

  testWidgets('no words at all', (tester) async {
    await pumpApp(tester, location: '/flashcards', now: now);
    expect(find.text('No words to review'), findsOneWidget);
  });

  group('session corners', () {
    testWidgets('a word deleted while its card waits is skipped', (tester) async {
      final h = await pumpApp(tester, location: '/flashcards', now: now, words: due3());
      await h.container.read(savedWordsProvider.notifier).remove('grind');
      await tester.tap(find.byKey(const ValueKey('answer-Got it')));
      await tester.pumpAndSettle();
      expect(find.text('punctual'), findsOneWidget, reason: 'grind was deleted, so punctual is next');
    });

    testWidgets('keyboard: the left arrow is Study again', (tester) async {
      await pumpApp(tester, location: '/flashcards', now: now, words: due3());
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(counter(tester, 'Study again'), '1');
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.pumpAndSettle();
      expect(counter(tester, 'Study again'), '1', reason: 'other keys do nothing');
    });

    testWidgets('screen readers answer through the card\'s actions', (tester) async {
      await pumpApp(tester, location: '/flashcards', now: now, words: due3());
      Map<CustomSemanticsAction, VoidCallback> actions() => tester
          .widget<Semantics>(find.byWidgetPredicate((w) => w is Semantics && w.properties.label == 'Flashcard, tap to flip'))
          .properties
          .customSemanticsActions!;
      actions()[const CustomSemanticsAction(label: 'Study again')]!();
      await tester.pumpAndSettle();
      expect(counter(tester, 'Study again'), '1');
      actions()[const CustomSemanticsAction(label: 'Got it')]!();
      await tester.pumpAndSettle();
      expect(counter(tester, 'Got it'), '1');
    });

    testWidgets('Back leaves for My words', (tester) async {
      await pumpApp(tester, location: '/flashcards', now: now, words: due3());
      await tester.tap(find.byTooltip('Back to My words'));
      await tester.pumpAndSettle();
      expect(find.text('Review flashcards'), findsOneWidget);
    });

    testWidgets('no words: Find a video goes Home', (tester) async {
      await pumpApp(tester, location: '/flashcards', now: now);
      await tester.tap(find.text('Find a video'));
      await tester.pumpAndSettle();
      expect(find.text('route:home'), findsOneWidget);
    });

    testWidgets('the back shows the dictionary definition when there is one', (tester) async {
      final w = due3().first;
      final withDef = SavedWord(
        word: w.word,
        entry: DictEntry(lemma: 'commute', ipaUs: '', ipaUk: '', pos: 'noun', meaning: w.entry.meaning, definition: 'a regular journey to work', tip: ''),
        sentence: w.sentence,
        videoId: w.videoId,
        at: w.at,
        savedAt: w.savedAt,
        card: w.flashcard,
      );
      await pumpApp(tester, location: '/flashcards', now: now, words: [withDef]);
      await tester.tap(find.text('Tap to flip').last);
      await tester.pumpAndSettle();
      expect(find.text('a regular journey to work'), findsOneWidget);
    });

    testWidgets('words that fell due during the session: the summary starts another round, also when the screen was opened by a link', (tester) async {
      final h = await pumpApp(tester, location: '/flashcards', now: now, words: [due3().first]);
      await h.container.read(savedWordsProvider.notifier).save(word('late', card: reviewCard(now, inDays: -0.2)));
      await tester.tap(find.byKey(const ValueKey('answer-Got it')));
      await tester.pumpAndSettle();
      expect(find.text('Session complete'), findsOneWidget);
      await tester.tap(find.text('Review 1 more'));
      await tester.pumpAndSettle();
      expect(find.text('late'), findsOneWidget);
      expect(find.text('1 of 1'), findsOneWidget);
    });
  });

  group('review #12 and #28', () {
    testWidgets('Got it and Study again are real buttons, so grading works without swiping', (tester) async {
      final handle = tester.ensureSemantics();
      final h = await pumpApp(tester, location: '/flashcards', now: now, words: due3());
      expect(tester.getSemantics(find.byKey(const ValueKey('answer-Got it'))), matchesSemantics(isButton: true, hasTapAction: true, hasFocusAction: true, isFocusable: true, label: 'Got it', value: '0 so far'));
      expect(tester.getSemantics(find.byKey(const ValueKey('answer-Study again'))), matchesSemantics(isButton: true, hasTapAction: true, hasFocusAction: true, isFocusable: true, label: 'Study again', value: '0 so far'));
      expect(tester.getSize(find.byKey(const ValueKey('answer-Got it'))).height, greaterThanOrEqualTo(44));

      await tester.tap(find.byKey(const ValueKey('answer-Got it')));
      await tester.pumpAndSettle();
      expect(find.text('2 of 3'), findsOneWidget);
      expect(counter(tester, 'Got it'), '1');
      expect(h.words.firstWhere((w) => w.key == 'commute').flashcard.lastReview, now.toUtc());

      await tester.tap(find.byKey(const ValueKey('answer-Study again')));
      await tester.pumpAndSettle();
      expect(counter(tester, 'Study again'), '1');
      expect(find.text('3 of 4'), findsOneWidget, reason: 'the card comes back later in the session');
      handle.dispose();
    });

    testWidgets('the swipe hint shows on the first card only', (tester) async {
      await pumpApp(tester, location: '/flashcards', now: now, words: due3());
      const hint = '← Swipe left: study again · Swipe right: got it →';
      expect(find.text(hint), findsOneWidget);
      await swipe(tester, 300);
      expect(find.text('2 of 3'), findsOneWidget);
      expect(find.text(hint), findsNothing);
    });

    testWidgets('320 px wide: the answer buttons and Watch this moment fit', (tester) async {
      await pumpApp(tester, location: '/flashcards', now: now, words: due3());
      tester.view.physicalSize = const Size(320 * 3, 568 * 3);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final label = find.text('Watch this moment');
      final painted = tester.renderObject<RenderParagraph>(label);
      expect(painted.didExceedMaxLines, isFalse, reason: 'review #25: not cut off');
      expect(tester.getRect(find.byKey(const ValueKey('answer-Got it'))).right, lessThanOrEqualTo(320));
    });
  });

  group('room to spare or little height (QA round 5)', () {
    Future<void> pumpAt(WidgetTester tester, Size size) async {
      await pumpApp(tester, location: '/flashcards', now: now, words: due3());
      tester.view.physicalSize = size * 3;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    testWidgets('a phone held sideways puts the card beside its buttons, at a usable height (Android M2)', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpAt(tester, const Size(844, 390));
      final face = tester.getRect(find.bySemanticsLabel(RegExp('^Flashcard, tap to flip')));
      expect(face.height, greaterThan(250), reason: 'not a 120 px strip');
      final again = tester.getRect(find.byKey(const ValueKey('answer-Study again')));
      final gotIt = tester.getRect(find.byKey(const ValueKey('answer-Got it')));
      expect(again.left, greaterThanOrEqualTo(face.right), reason: 'beside the card');
      expect(gotIt.top, greaterThanOrEqualTo(again.bottom), reason: 'stacked');
      expect(gotIt.right, lessThanOrEqualTo(844));
      expect(tester.getRect(find.text('Watch this moment')).left, greaterThanOrEqualTo(face.right));
      expect(tester.getRect(find.byTooltip('Undo last card')).bottom, lessThanOrEqualTo(390));
      handle.dispose();
    });

    testWidgets('a tablet keeps the card a readable size, its buttons under it (iPad H2)', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpAt(tester, const Size(1180, 820));
      final face = tester.getRect(find.bySemanticsLabel(RegExp('^Flashcard, tap to flip')));
      expect(face.width, lessThanOrEqualTo(FlashcardLayout.cardMaxWidth));
      expect(face.center.dx, closeTo(590, 0.5));
      final again = tester.getRect(find.byKey(const ValueKey('answer-Study again')));
      final gotIt = tester.getRect(find.byKey(const ValueKey('answer-Got it')));
      expect(again.top, greaterThanOrEqualTo(face.bottom), reason: 'under the card');
      expect(again.left, greaterThanOrEqualTo(face.left - 16), reason: 'under the card, not at the page edge');
      expect(gotIt.right, lessThanOrEqualTo(face.right + 16));
      handle.dispose();
    });

    test('the side-by-side rule', () {
      expect(FlashcardLayout.sideBySide(const Size(844, 330)), isTrue);
      expect(FlashcardLayout.sideBySide(const Size(390, 700)), isFalse);
      expect(FlashcardLayout.sideBySide(const Size(1180, 700)), isFalse, reason: 'tall enough for the buttons under the card');
      expect(FlashcardLayout.sideBySide(const Size(320, 400)), isFalse, reason: 'too narrow to share');
    });
  });
}
