import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/core/pos.dart';
import 'package:solo_tube/core/words.dart';
import 'package:solo_tube/features/premium/premium_screen.dart';
import 'package:solo_tube/features/words/word_detail_sheet.dart';
import 'package:solo_tube/features/words/words_pdf.dart';
import 'package:solo_tube/features/words/word_limit_sheet.dart';
import 'package:solo_tube/models/fsrs.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/widgets/sheets.dart';

import 'support/fakes.dart';
import 'support/harness.dart';

final now = DateTime(2026, 12, 18, 10);

List<SavedWord> sample() => [
  word('commute', meaning: 'quãng đường đi làm hằng ngày', card: reviewCard(now, inDays: -0.5)),
  word('affordable', meaning: 'giá cả phải chăng', pos: 'adjective', card: reviewCard(now, inDays: -0.1)),
  word('swear by', meaning: 'rất tin dùng (cái gì)', pos: 'phrasal verb', card: reviewCard(now, inDays: 3)),
  word('punctual', meaning: 'đúng giờ', pos: 'adjective', card: reviewCard(now, inDays: 40, stability: 45)),
];

void main() {
  testWidgets('empty state invites to find a video', (tester) async {
    await pumpApp(tester, now: now);
    expect(find.text('My words'), findsOneWidget);
    expect(find.text('No saved words yet'), findsOneWidget);
    await tester.tap(find.text('Find a video'));
    await tester.pumpAndSettle();
    expect(find.text('route:home'), findsOneWidget);
  });

  testWidgets('summary, filter chips with counts, rows with due labels, badge', (tester) async {
    await pumpApp(tester, now: now, words: sample());
    expect(find.text('Ready to review'), findsOneWidget);
    expect(find.text('4 words'), findsOneWidget); // saved
    expect(find.text('All 4'), findsOneWidget);
    expect(find.text('Review 2'), findsOneWidget);
    expect(find.text('Learning 1'), findsOneWidget);
    expect(find.text('Mastered 1'), findsOneWidget);
    expect(find.text('Due today'), findsNWidgets(2));
    expect(find.text('In 3 days'), findsOneWidget);
    expect(find.text('Mastered'), findsOneWidget);
    expect(find.text('giá cả phải chăng'), findsOneWidget);
    expect(find.textContaining('phr. v.', findRichText: true), findsOneWidget);
    // Bottom nav badge: two words due.
    expect(find.text('2'), findsOneWidget);
    expect(find.bySemanticsLabel('Words, 2 words due'), findsOneWidget);

    await tester.tap(find.text('Mastered 1'));
    await tester.pumpAndSettle();
    expect(find.text('đúng giờ'), findsOneWidget);
    expect(find.text('giá cả phải chăng'), findsNothing);

    await tester.tap(find.text('Learning 1'));
    await tester.pumpAndSettle();
    expect(find.text('rất tin dùng (cái gì)'), findsOneWidget);
    expect(find.text('đúng giờ'), findsNothing);
  });

  testWidgets('words the account could not take are listed as kept on this device', (tester) async {
    await pumpApp(
      tester,
      now: now,
      prefs: {
        'saved_words': jsonEncode([for (final w in sample()) w.toJson()]),
        'words_sync': jsonEncode({
          'outbox': <Object>[],
          'cursor': '0',
          'over_limit': ['swear by', 'punctual'],
        }),
      },
    );
    await tester.pumpAndSettle();
    expect(find.text('All 4'), findsOneWidget, reason: 'no word is dropped');
    expect(find.text('2 words are only on this device'), findsOneWidget);
    expect(find.byTooltip('Only on this device'), findsNWidgets(2));
    await tester.tap(find.text('2 words are only on this device'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Unlimited saved words', findRichText: true), findsWidgets);
  });

  testWidgets('speaker plays the word', (tester) async {
    final h = await pumpApp(tester, now: now, words: sample());
    await tester.tap(find.byTooltip('Play pronunciation of commute'));
    expect(h.pronouncer.spoken, ['commute']);
  });

  testWidgets('swipe to delete with undo', (tester) async {
    final h = await pumpApp(tester, now: now, words: sample());
    await tester.drag(find.text('giá cả phải chăng'), const Offset(-500, 0));
    await tester.pumpAndSettle();
    expect(find.text('giá cả phải chăng'), findsNothing);
    expect(h.words.map((w) => w.key), isNot(contains('affordable')));
    expect(find.text('Removed “affordable”'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(find.text('giá cả phải chăng'), findsOneWidget);
    expect(h.words.firstWhere((w) => w.key == 'affordable').flashcard.stability, 5); // card kept
  });

  testWidgets('the Undo message goes away by itself (QA round 5 M3)', (tester) async {
    await pumpApp(tester, now: now, words: sample());
    await tester.drag(find.text('giá cả phải chăng'), const Offset(-500, 0));
    await tester.pumpAndSettle();
    expect(find.text('Removed “affordable”'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('Removed “affordable”'), findsNothing);
    expect(find.text('Undo'), findsNothing);
  });

  testWidgets('a row opens the word sheet; Watch this moment jumps to the video', (tester) async {
    await pumpApp(tester, now: now, words: sample());
    await tester.tap(find.text('commute n.', findRichText: true));
    await tester.pumpAndSettle();
    expect(find.text('TIẾNG VIỆT'), findsOneWidget);
    expect(find.text('/commute/ · noun'), findsOneWidget);
    expect(find.textContaining('I like to commute', findRichText: true), findsOneWidget);
    await tester.tap(find.text('Watch this moment'));
    await tester.pumpAndSettle();
    expect(find.text('route:watch vid00000001 t=12.0'), findsOneWidget);
  });

  testWidgets('Review flashcards and Dictation open their screens', (tester) async {
    await pumpApp(tester, now: now, words: sample());
    await tester.tap(find.text('Dictation'));
    await tester.pumpAndSettle();
    expect(find.text('route:dictation'), findsOneWidget);
    Navigator.of(tester.element(find.text('route:dictation'))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Review flashcards'));
    await tester.pumpAndSettle();
    expect(find.text('Flashcards'), findsOneWidget);
    expect(find.text('1 of 2'), findsOneWidget);
  });

  testWidgets('export is a Premium feature', (tester) async {
    await pumpApp(tester, now: now, words: sample());
    await tester.tap(find.byTooltip('Export to PDF (Premium)'));
    await tester.pumpAndSettle();
    expect(find.text('Understand every word you hear'), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('premium-highlight')), matching: find.textContaining('PDF export')), findsOneWidget);
  });

  testWidgets('Premium exports the saved words to PDF', (tester) async {
    final exported = <List<SavedWord>>[];
    await pumpApp(
      tester,
      now: now,
      words: sample(),
      prefs: {
        'settings': jsonEncode({'dev_premium': true}),
      },
      overrides: [wordsPdfExporterProvider.overrideWithValue((w) async => exported.add(w))],
    );
    await tester.tap(find.byTooltip('Export to PDF'));
    await tester.pumpAndSettle();
    expect(exported.single.length, sample().length);
  });

  group('export corners', () {
    final premium = {
      'settings': jsonEncode({'dev_premium': true}),
    };

    testWidgets('nothing saved: no export button', (tester) async {
      await pumpApp(tester, now: now, prefs: premium);
      expect(find.byKey(const ValueKey('words-export')), findsNothing);
    });

    testWidgets('a failed PDF says so, and export works again after', (tester) async {
      var fail = true, made = 0;
      await pumpApp(
        tester,
        now: now,
        words: sample(),
        prefs: premium,
        overrides: [
          wordsPdfExporterProvider.overrideWithValue((w) async {
            if (fail) throw StateError('no fonts');
            made++;
          }),
        ],
      );
      await tester.tap(find.byTooltip('Export to PDF'));
      await tester.pump();
      expect(find.text('Couldn’t create the PDF. Try again.'), findsOneWidget);
      fail = false;
      await tester.tap(find.byTooltip('Export to PDF'));
      await tester.pumpAndSettle();
      expect(made, 1);
    });
  });

  testWidgets('an empty filter says what would be there', (tester) async {
    await pumpApp(tester, now: now, words: [word('commute', card: reviewCard(now, inDays: 3))]);
    await tester.tap(find.text('Review 0'));
    await tester.pumpAndSettle();
    expect(find.text('Nothing to review right now. Nice work!'), findsOneWidget);
    await tester.tap(find.text('Mastered 0'));
    await tester.pumpAndSettle();
    expect(find.text('Words you know well for weeks show up here.'), findsOneWidget);
  });

  testWidgets('sheets from the Words tab cover the tab bar and are opaque', (tester) async {
    await pumpApp(tester, now: now, words: sample());
    final screen = tester.getSize(find.byType(MaterialApp));

    // Word detail sheet: on the root navigator, down to the bottom edge (over the nav).
    await tester.tap(find.text('commute n.', findRichText: true));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(WordDetailSheet)).bottom, screen.height);
    expect(tester.getRect(find.text('Watch this moment')).bottom, lessThan(screen.height - 16));
    // The tab bar is under the barrier now: a tap there closes the sheet, it does not switch tabs.
    await tester.tapAt(Offset(screen.width * 0.875, 20));
    await tester.pumpAndSettle();
    expect(find.byType(WordDetailSheet), findsNothing);

    // Premium: a full screen over the tab bar.
    await tester.tap(find.byTooltip('Export to PDF (Premium)'));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(PremiumScreen)), Offset.zero & screen);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(PremiumScreen), findsNothing);
  });

  test('part-of-speech labels are short everywhere, lists included', () {
    expect(shortPos('noun'), 'n.');
    expect(shortPos('Adjective'), 'adj.');
    expect(shortPos('preposition, adverb'), 'prep., adv.');
    expect(shortPos('noun, verb, adjective'), 'n., v., adj.');
    expect(shortPos('noun/verb'), 'n., v.');
    expect(shortPos('phrasal verb'), 'phr. v.');
    expect(shortPos('suffix'), 'suffix');
    expect(shortPos(''), '');
  });

  testWidgets('one word due: the tab says "1 word due"', (tester) async {
    await pumpApp(tester, now: now, words: sample().take(1).toList());
    expect(find.bySemanticsLabel('Words, 1 word due'), findsOneWidget);
  });

  testWidgets('light mode renders', (tester) async {
    await pumpApp(tester, now: now, words: sample(), light: true);
    expect(find.text('Review 2'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Free near the word limit: "49 of 50 words"; Premium: the plain count (QA round 4 #17)', (tester) async {
    final many = [for (var i = 0; i < 49; i++) word('w$i', card: reviewCard(now, inDays: 2))];
    await pumpApp(tester, now: now, words: many);
    expect(find.text('49 of 50 words', findRichText: true), findsOneWidget);
    await pumpApp(tester, now: now, words: many.take(39).toList());
    expect(find.text('39 words'), findsOneWidget, reason: 'far from the limit');
    await pumpApp(
      tester,
      now: now,
      words: many,
      prefs: {
        'settings': jsonEncode({'dev_premium': true}),
      },
    );
    expect(find.text('49 words'), findsOneWidget);
    expect(find.byKey(const ValueKey('saved-of-limit')), findsNothing);
  });

  testWidgets('full Free list: the limit sheet offers Premium and clears mastered words', (tester) async {
    final full = [
      for (var i = 0; i < 49; i++) word('w$i', card: reviewCard(now, inDays: 2)),
      word('punctual', card: reviewCard(now, inDays: 40, stability: 45)),
    ];
    final h = await pumpApp(tester, now: now, words: full);
    final result = await h.container.read(savedWordsProvider.notifier).save(word('extra'));
    expect(result, SaveResult.limitReached);
    showWordLimitSheet(tester.element(find.text('My words')));
    await tester.pumpAndSettle();
    expect(find.text('Your word list is full'), findsOneWidget);
    expect(find.text('50 / 50'), findsOneWidget);
    expect(find.text('1 mastered word can be cleared'), findsOneWidget);
    await tester.tap(find.text('Remove mastered words'));
    await tester.pumpAndSettle();
    expect(find.text('Removed 1 mastered word'), findsOneWidget);
    expect(h.words, hasLength(49));
    expect(await h.container.read(savedWordsProvider.notifier).save(word('extra')), SaveResult.saved);
  });

  testWidgets('the limit sheet\'s Premium option closes it and opens Premium', (tester) async {
    final full = [for (var i = 0; i < 50; i++) word('w$i', card: reviewCard(now, inDays: 2))];
    await pumpApp(tester, now: now, words: full);
    showWordLimitSheet(tester.element(find.text('My words')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Try Premium free for 7 days'));
    await tester.pumpAndSettle();
    expect(find.text('Your word list is full'), findsNothing);
    expect(find.byType(PremiumScreen), findsOneWidget);
  });

  testWidgets('the word detail sheet pronounces the word', (tester) async {
    final h = await pumpApp(tester, now: now, words: sample());
    await tester.tap(find.text('commute n.', findRichText: true));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Play pronunciation'));
    await tester.pump();
    expect(h.pronouncer.spoken, ['commute']);
  });

  testWidgets('a sentence without the saved form highlights the dictionary form', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Material(child: HighlightedSentence(sentence: 'I commute by train.', word: 'commuting', lemma: 'commute')),
      ),
    );
    final rich = tester.widget<Text>(find.byType(Text)).textSpan! as TextSpan;
    final bold = rich.children!.whereType<TextSpan>().singleWhere((s) => s.style?.fontWeight == FontWeight.w700);
    expect(bold.text, 'commute');
  });

  testWidgets('the limit sheet opened from the player\'s word sheet keeps its room under the subtitle line (QA round 7 iPad M1)', (tester) async {
    final full = [for (var i = 0; i < 50; i++) word('w$i', card: reviewCard(now, inDays: 2))];
    await pumpApp(tester, now: now, words: full);
    final ctx = tester.element(find.text('My words'));
    showAppSheet<void>(context: ctx, builder: (_) => const SheetRoom(maxHeight: 300, child: WordLimitSheet()));
    await tester.pumpAndSettle();
    final sheet = find.ancestor(of: find.text('Your word list is full'), matching: find.byType(SingleChildScrollView)).first;
    expect(tester.getSize(sheet).height, lessThanOrEqualTo(300));
  });

  testWidgets('full Free list with nothing mastered: still a way to free a place (My words, swipe to remove)', (tester) async {
    final full = [for (var i = 0; i < 50; i++) word('w$i', card: reviewCard(now, inDays: 2))];
    await pumpApp(tester, location: '/profile', now: now, words: full);
    showWordLimitSheet(tester.element(find.byType(Scaffold).first));
    await tester.pumpAndSettle();
    expect(find.text('No mastered words yet'), findsOneWidget);
    expect(find.byKey(const ValueKey('word-limit-manage')), findsOneWidget);
    await tester.tap(find.text('Remove words yourself'));
    await tester.pumpAndSettle();
    expect(find.text('Your word list is full'), findsNothing);
    expect(find.text('My words'), findsOneWidget, reason: 'the list, where a swipe removes a word');
  });

  testWidgets('Free: the export icon carries the Premium mark; Premium: no mark', (tester) async {
    await pumpApp(tester, now: now, words: sample());
    expect(find.byKey(const ValueKey('words-export-premium')), findsOneWidget);
    await pumpApp(
      tester,
      now: now,
      words: sample(),
      prefs: {
        'settings': jsonEncode({'dev_premium': true}),
      },
    );
    expect(find.byKey(const ValueKey('words-export-premium')), findsNothing);
  });

  testWidgets('the summary scrolls away with the list; the filter chips stay pinned (393x659)', (tester) async {
    final many = [
      for (var i = 0; i < 30; i++)
        word(
          'word$i',
          meaning: 'nghĩa $i',
          card: reviewCard(now, inDays: 2.0 + i),
        ),
    ];
    await pumpApp(tester, now: now, words: many);
    tester.view.physicalSize = const Size(393 * 3, 659 * 3);
    await tester.pumpAndSettle();
    expect(find.text('Ready to review'), findsOneWidget);
    await tester.drag(find.byKey(const ValueKey('words-scroll')), const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(find.text('Ready to review').hitTestable(), findsNothing, reason: 'the summary scrolled away');
    final chips = tester.getRect(find.text('All 30'));
    expect(chips.top, lessThan(120), reason: 'chips pinned under the title');
    final scroll = tester.getRect(find.byKey(const ValueKey('words-scroll')));
    final listHeight = scroll.bottom - chips.bottom;
    expect(listHeight, greaterThan(400), reason: 'most of the screen is the list (was ~300 px)');
    expect(tester.takeException(), isNull);
  });

  test('FSRS card of a sample word is not new', () {
    expect(sample().first.flashcard.state, CardState.review);
  });
}
