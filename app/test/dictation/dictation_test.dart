import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/core/entitlements.dart';
import 'package:solo_tube/core/platform/browser_history.dart';
import 'package:solo_tube/core/platform/route_back_trap.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/features/dictation/checker.dart';
import 'package:solo_tube/features/dictation/dictation_audio.dart';
import 'package:solo_tube/features/dictation/dictation_controller.dart';
import 'package:solo_tube/features/dictation/dictation_items.dart';
import 'package:solo_tube/features/dictation/dictation_screen.dart';
import 'package:solo_tube/widgets/common.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/theme/colors.dart';

import '../support/dictation_fakes.dart';
import '../platform/route_back_trap_test.dart' show FakeHistory;
import '../support/harness.dart' show loadFonts;
import '../support/small_targets.dart';
import '../support/touch_area.dart';

Cue cue(int i, double s, double e, String en, [String tr = '']) => Cue(index: i, start: s, end: e, en: en, tr: tr);

/// A video's subtitles: whole sentences, a sentence cut over two lines, fillers.
List<Cue> videoCues() => [
  cue(1, 0, 2, 'Hi.'),
  cue(2, 2, 5, 'Trains here leave on time, to the second.', 'Tàu ở đây chạy đúng giờ, đến từng giây.'),
  cue(3, 5.2, 7, 'And when one is late by a minute,', 'Và khi một chuyến trễ một phút,'),
  cue(4, 7, 9.5, 'the company says sorry to everyone.', 'công ty xin lỗi mọi người.'),
  cue(5, 9.6, 10, '[Music]'),
  cue(6, 10, 12.5, 'that is what makes it special.'),
  cue(7, 13, 15, 'People here really trust the schedule.', 'Người dân ở đây rất tin lịch trình.'),
  cue(8, 15, 28, 'This one is way too long to be a dictation sentence because it keeps going on and on and on forever.'),
];

void main() {
  group('sentences', () {
    test('joins lines into sentences and keeps good lengths', () {
      final s = sentencesFromCues('vid00000001', 'Trains', videoCues());
      expect(s.map((i) => i.en), [
        'Trains here leave on time, to the second.',
        'And when one is late by a minute, the company says sorry to everyone.',
        'People here really trust the schedule.',
      ]);
      final joined = s[1];
      expect(joined.cue, 3);
      expect(joined.start, 5.2);
      expect(joined.end, 9.5);
      expect(joined.tr, 'Và khi một chuyến trễ một phút, công ty xin lỗi mọi người.');
      expect(joined.key, 'vid00000001:3');
    });

    test('a long pause splits a sentence', () {
      final s = sentencesFromCues('v', 't', [cue(1, 0, 2, 'When we got there,'), cue(2, 6, 8, 'nobody was home at all.')]);
      expect(s, isEmpty);
    });

    test('sentenceAt finds the whole sentence of a saved word, or its line', () {
      final cues = videoCues();
      expect(sentenceAt('v', 't', cues, 7)!.en, startsWith('And when one is late'));
      expect(sentenceAt('v', 't', cues, 7)!.fromSavedWord, isTrue);
      // A line that is not a good sentence on its own: kept leniently.
      expect(sentenceAt('v', 't', cues, 10)!.en, 'that is what makes it special.');
      expect(sentenceAt('v', 't', cues, 100), isNull);
    });

    test('order: saved first, videos alternate, recent last, stable per seed', () {
      DictationItem it(String v, int c, {bool saved = false}) =>
          DictationItem(videoId: v, videoTitle: '', cue: c, start: 0, end: 1, en: 'x', tr: '', fromSavedWord: saved);
      final saved = [it('a', 9, saved: true)];
      final others = [it('a', 1), it('a', 2), it('a', 9), it('b', 1), it('b', 2)];
      final o1 = orderDictation(saved: saved, others: others, recent: {'b:1'}, seed: 7);
      final o2 = orderDictation(saved: saved, others: others, recent: {'b:1'}, seed: 7);
      expect(o1.map((i) => i.key), o2.map((i) => i.key));
      expect(o1.first.key, 'a:9');
      expect(o1.where((i) => i.key == 'a:9').length, 1, reason: 'no duplicates');
      expect(o1.last.key, 'b:1');
      expect(o1.length, 5);
      // Videos alternate.
      final middle = o1.sublist(1, 4).map((i) => i.videoId).toList();
      expect(middle[0] != middle[1] || middle[1] != middle[2], isTrue);
    });
  });

  group('quota', () {
    late FakeRepo repo;
    late ProviderContainer c;
    var now = DateTime(2026, 12, 18, 10);

    Future<void> setUp0() async {
      repo = FakeRepo();
      final local = await freshStore();
      c = ProviderContainer(
        overrides: [
          localStoreProvider.overrideWithValue(local),
          repositoryProvider.overrideWithValue(repo),
          authServiceProvider.overrideWithValue(FakeAuth()),
          dictationClockProvider.overrideWithValue(() => now),
        ],
      );
      addTearDown(c.dispose);
    }

    DictationItem item(int i) => DictationItem(videoId: 'vid00000001', videoTitle: '', cue: i, start: 0, end: 1, en: 'a b c d', tr: '');
    const r = DictationResult([], right: 3, total: 4);

    test('counts once per sentence, mirrors to the server, resets at local midnight', () async {
      now = DateTime(2026, 12, 18, 10);
      await setUp0();
      final n = c.read(dictationQuotaProvider.notifier);
      expect(c.read(dictationQuotaProvider).used, 0);
      expect(await n.complete(item(1), r), isTrue);
      expect(await n.complete(item(1), r), isFalse);
      await n.complete(item(2), r);
      await Future<void>.delayed(Duration.zero);
      expect(c.read(dictationQuotaProvider).used, 2);
      expect(repo.dictationCalls, ['vid00000001:1', 'vid00000001:2']);
      expect(n.recentKeys, {'vid00000001:1', 'vid00000001:2'});
      now = DateTime(2026, 12, 19, 0, 1);
      await n.refresh();
      expect(c.read(dictationQuotaProvider).day, '2026-12-19');
      expect(c.read(dictationQuotaProvider).used, 0);
    });

    test('server count from another device wins when higher', () async {
      await setUp0();
      repo.serverUsed = 4;
      await c.read(dictationQuotaProvider.notifier).refresh();
      final q = c.read(dictationQuotaProvider);
      expect(q.used, 4);
      expect(q.counterText, '1 free sentence left today');
      await c.read(dictationQuotaProvider.notifier).complete(item(9), r);
      expect(c.read(dictationQuotaProvider).reached, isTrue);
      expect(c.read(dictationQuotaProvider).counterText, 'No free sentences left today');
    });

    test('offline completions are kept and sent later', () async {
      await setUp0();
      repo.offline = true;
      final n = c.read(dictationQuotaProvider.notifier);
      await n.complete(item(1), r);
      await n.complete(item(2), r);
      await Future<void>.delayed(Duration.zero);
      expect(repo.dictationCalls, isEmpty);
      expect(c.read(dictationQuotaProvider).used, 2);
      repo.offline = false;
      await n.refresh();
      expect(repo.dictationCalls, ['vid00000001:1', 'vid00000001:2']);
      expect(c.read(dictationQuotaProvider).used, 2);
    });

    test('counter only when 20% or less is left; Premium has none', () async {
      await setUp0();
      expect(showFreeCounter(5, 5), isFalse);
      expect(showFreeCounter(2, 5), isFalse);
      expect(showFreeCounter(1, 5), isTrue);
      expect(showFreeCounter(0, 5), isTrue);
      expect(c.read(dictationQuotaProvider).counterText, isNull);
      await c.read(entitlementProvider.notifier).setDevPremium(true);
      for (var i = 0; i < 7; i++) {
        await c.read(dictationQuotaProvider.notifier).complete(item(i), r);
      }
      expect(c.read(dictationQuotaProvider).reached, isFalse);
      expect(c.read(dictationQuotaProvider).counterText, isNull);
    });
  });

  group('screen', () {
    setUpAll(loadAppFonts);
    late FakeRepo repo;
    late FakeAudio audio;

    Future<void> pumpScreen(
      WidgetTester tester, {
      int serverUsed = 0,
      String? videoId,
      List<Cue>? cues,
      bool routed = false,
      Size size = const Size(390, 844),
      BrowserHistory? history,
      List<NavigatorObserver> observers = const [],
    }) async {
      tester.view.physicalSize = size * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      repo = FakeRepo(subs: {'vid00000001': cues ?? videoCues()}, sources: [card('vid00000001', 'Why Japanese trains are never late')])
        ..serverUsed = serverUsed
        ..dict['second'] = const DictEntry(lemma: 'second', ipaUs: '', ipaUk: '', pos: 'noun', meaning: 'giây', definition: '', tip: '');
      audio = FakeAudio();
      final local = await freshStore();
      await tester.pumpWidget(
        harness(
          local: local,
          repo: repo,
          overrides: [segmentAudioFactoryProvider.overrideWithValue(() => audio), dictationClockProvider.overrideWithValue(() => DateTime(2026, 12, 18, 9))],
          child: DictationScreen(videoId: videoId, history: history),
          routed: routed,
          observers: observers,
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> answer(WidgetTester tester, String text) async {
      await tester.enterText(find.byKey(const ValueKey('dictation-input')), text);
      await tester.pump();
      await tester.tap(find.text('Check'));
      await tester.pumpAndSettle();
    }

    String sentenceShown(WidgetTester tester) => tester.widget<Text>(find.textContaining('From “')).data!;

    testWidgets('a tablet keeps the exercise a readable width, in the middle (QA round 5 iPad H2)', (tester) async {
      await pumpScreen(tester, videoId: 'vid00000001', size: const Size(820, 1180));
      final input = tester.getRect(find.byKey(const ValueKey('dictation-input')));
      final check = tester.getRect(find.widgetWithText(PrimaryButton, 'Check'));
      expect(check.width, lessThanOrEqualTo(dictationMaxWidth));
      expect(check.center.dx, closeTo(410, 0.5));
      expect(input.width, lessThanOrEqualTo(dictationMaxWidth));
      expect(input.center.dx, closeTo(410, 0.5));
    });

    testWidgets('a phone uses its whole width', (tester) async {
      await pumpScreen(tester, videoId: 'vid00000001');
      expect(tester.getRect(find.widgetWithText(PrimaryButton, 'Check')).width, greaterThan(390 - 64));
    });

    group('a phone held sideways (QA round 6 Android N3)', () {
      for (final size in const [Size(640, 360), Size(915, 412)]) {
        testWidgets('${size.width.toInt()}x${size.height.toInt()}: card left, answer right; with the keyboard up the field is whole and in view', (tester) async {
          await pumpScreen(tester, videoId: 'vid00000001', size: size);
          final card = tester.getRect(find.byKey(const ValueKey('dictation-video')));
          final field = tester.getRect(find.byKey(const ValueKey('dictation-input')));
          expect(field.left, greaterThanOrEqualTo(card.right), reason: 'side by side');
          expect(field.bottom, lessThanOrEqualTo(size.height), reason: 'the answer is in view on open');
          final check = tester.getRect(find.widgetWithText(PrimaryButton, 'Check'));
          expect(check.top, greaterThanOrEqualTo(field.bottom), reason: 'Check right under the answer');
          expect(check.left, greaterThanOrEqualTo(card.right));

          await tester.tap(find.byKey(const ValueKey('dictation-input')));
          await tester.enterText(find.byKey(const ValueKey('dictation-input')), 'trains here');
          final keyboard = size.height * 0.55;
          tester.view.viewInsets = FakeViewPadding(bottom: keyboard * 3);
          addTearDown(tester.view.resetViewInsets);
          await tester.pumpAndSettle();
          final typed = tester.getRect(find.byKey(const ValueKey('dictation-input')));
          expect(typed.height, greaterThanOrEqualTo(60), reason: 'not a sliver');
          expect(typed.bottom, lessThanOrEqualTo(size.height - keyboard + 0.5), reason: 'above the keyboard');
          expect(typed.top, greaterThanOrEqualTo(0));
          expect(find.text('trains here'), findsOneWidget);
        });
      }

      testWidgets('turning the phone with the keyboard up keeps the field focused (QA round 7 Android L1)', (tester) async {
        await pumpScreen(tester, videoId: 'vid00000001', size: const Size(412, 915));
        final input = find.byKey(const ValueKey('dictation-input'));
        await tester.tap(input);
        await tester.enterText(input, 'history first');
        await tester.pump();
        bool focused() => tester.widget<EditableText>(find.descendant(of: input, matching: find.byType(EditableText))).focusNode.hasFocus;
        expect(focused(), isTrue);
        expect(tester.testTextInput.isVisible, isTrue);
        for (final size in const [Size(915, 412), Size(412, 915)]) {
          tester.view.physicalSize = size * 3;
          await tester.pumpAndSettle();
          expect(find.text('history first'), findsOneWidget, reason: '$size: the text is kept');
          expect(focused(), isTrue, reason: '$size: the field keeps focus');
          expect(tester.testTextInput.isVisible, isTrue, reason: '$size: the keyboard stays up');
        }
        // Not focused before the turn: not focused after it.
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pump();
        tester.view.physicalSize = const Size(915, 412) * 3;
        await tester.pumpAndSettle();
        expect(focused(), isFalse);
      });

      testWidgets('the field is the same in both layouts, and focus lost in the turn comes back (QA round 8 Android M2)', (tester) async {
        await pumpScreen(tester, videoId: 'vid00000001', size: const Size(412, 915));
        final input = find.byKey(const ValueKey('dictation-input'));
        TextField field() => tester.widget<TextField>(input);
        final upright = (field().minLines, field().maxLines);
        await tester.tap(input);
        await tester.enterText(input, 'history first');
        await tester.pump();
        tester.view.physicalSize = const Size(915, 412) * 3;
        await tester.pumpAndSettle();
        expect((field().minLines, field().maxLines), upright, reason: 'a field whose settings change is made again on the web, unfocused');
        bool focused() => tester.widget<EditableText>(find.descendant(of: input, matching: find.byType(EditableText))).focusNode.hasFocus;
        // The browser dropped the focus in the turn (the web engine): it is asked for again.
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pump();
        expect(focused(), isFalse);
        (tester.state(find.byType(DictationScreen)) as dynamic).refocusAfterTurn();
        await tester.pump();
        expect(focused(), isTrue);
        expect(find.text('history first'), findsOneWidget);
        // A tap in the box under the two lines types in the field too.
        FocusManager.instance.primaryFocus?.unfocus();
        tester.view.physicalSize = const Size(412, 915) * 3;
        await tester.pumpAndSettle();
        final box = tester.getRect(find.ancestor(of: input, matching: find.byType(GestureDetector)).first);
        await tester.tapAt(Offset(box.center.dx, box.bottom - 4));
        await tester.pump();
        expect(focused(), isTrue);
      });

      testWidgets('turning the phone moves the card (and its hidden player), it is not built again', (tester) async {
        await pumpScreen(tester, videoId: 'vid00000001');
        final player = tester.element(find.byKey(const ValueKey('dictation-video')));
        tester.view.physicalSize = const Size(844, 390) * 3;
        await tester.pumpAndSettle();
        expect(tester.element(find.byKey(const ValueKey('dictation-video'))), same(player));
        tester.view.physicalSize = const Size(390, 844) * 3;
        await tester.pumpAndSettle();
        expect(tester.element(find.byKey(const ValueKey('dictation-video'))), same(player));
      });
    });

    testWidgets('a spelling slip is not red like a miss; a key says which is which (QA round 4 #19)', (tester) async {
      await pumpScreen(tester, videoId: 'vid00000001', cues: [videoCues()[1]]);
      await answer(tester, 'trains here leeve on time to second');
      expect(find.textContaining('7 of 8 words right.'), findsOneWidget);
      TextSpan span(String key, String text) {
        TextSpan? hit;
        tester.widget<RichText>(find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(RichText))).text.visitChildren((s) {
          if (s is TextSpan && s.text == text) hit = s;
          return hit == null;
        });
        return hit!;
      }

      final slip = span('dictation-sentence', 'leave');
      expect(slip.style?.decorationStyle, TextDecorationStyle.wavy);
      expect(slip.style?.color, isNull, reason: 'counted right: not red');
      expect(span('dictation-wrote', 'leeve').style?.decorationStyle, TextDecorationStyle.wavy);
      final missed = span('dictation-sentence', 'the');
      expect(missed.style?.fontWeight, FontWeight.w700);
      expect(missed.style?.decorationStyle, TextDecorationStyle.dotted);
      // QA round 5: a miss is red, never green (green means right in the app).
      final pal = tester.element(find.byKey(const ValueKey('dictation-sentence'))).pal;
      expect(missed.style?.color, pal.danger);
      expect(missed.style?.color, isNot(pal.accent));
      expect(span('dictation-key', 'Red').style?.color, pal.danger);
      expect(find.textContaining('small spelling slip, counted right', findRichText: true), findsOneWidget);
      expect(find.textContaining('Red: missed or wrong', findRichText: true), findsOneWidget);
    });

    testWidgets('listen, type, check, see the marks, save the missed word, next', (tester) async {
      await pumpScreen(tester, videoId: 'vid00000001', cues: [videoCues()[1]]);
      expect(find.text('Listen to the sentence and type what you hear.'), findsOneWidget);
      expect(sentenceShown(tester), 'From “Video vid00000001”');
      expect(audio.log.first, 'prepare vid00000001:2');
      expect(find.textContaining('free sentence'), findsNothing, reason: 'counter hidden with 5 left');

      // Controls.
      await tester.tap(find.byKey(const ValueKey('dictation-play')));
      await tester.pump();
      expect(audio.log, contains('play'));
      await tester.tap(find.text('0.75x'));
      await tester.pump();
      expect(audio.slow, isTrue);
      await tester.tap(find.text('Show hint'));
      await tester.pump();
      expect(find.text('Hide hint'), findsOneWidget);
      expect(find.text('T_____ h___ l____ o_ t___, t_ t__ s_____.'), findsOneWidget);

      // Check is disabled until something is typed.
      final check = tester.widget<FilledButton>(find.ancestor(of: find.text('Check'), matching: find.byType(FilledButton)));
      expect(check.onPressed, isNull);

      await answer(tester, 'trains here leave on time to the secant');
      expect(find.byKey(const ValueKey('dictation-result')), findsOneWidget);
      expect(find.textContaining('7 of 8 words right.'), findsOneWidget);
      // Review #28: what was typed and the sentence are two separate lines.
      String plain(String key) => (tester.widget<RichText>(find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(RichText))).text).toPlainText();
      expect(plain('dictation-wrote'), 'Trains here leave on time, to the secant');
      expect(plain('dictation-sentence'), isNot(contains('secant')));
      expect(plain('dictation-sentence'), endsWith('second.'));
      expect(find.text('YOU WROTE'), findsOneWidget);
      expect(find.textContaining('“second” here means'), findsOneWidget);
      expect(find.text('Tàu ở đây chạy đúng giờ, đến từng giây.'), findsOneWidget);
      expect(find.text('Hide hint'), findsNothing, reason: 'hint goes away once checked');
      // A 32 px pill, 48 px to touch (QA round 7 Android L4: 90x32).
      final save = find.byKey(const ValueKey('dictation-save-word'));
      final pill = find.descendant(of: save, matching: find.byType(Material));
      expect(tester.getSize(pill).height, 32);
      expect(tester.getSize(save).height, greaterThanOrEqualTo(48));
      expect(tester.getSize(save).width, greaterThanOrEqualTo(48));
      expectTouchArea(tester, pill, save);
      await tester.tap(find.text('Save word'));
      await tester.pumpAndSettle();
      expect(find.text('Saved'), findsOneWidget);
      expect(repo.dictationCalls, ['vid00000001:2']);

      await tester.tap(find.text('Next sentence'));
      await tester.pumpAndSettle();
      expect(find.text('That’s every sentence for now'), findsOneWidget);
    });

    testWidgets('the hidden video stays clear of the card’s rounded edge (review #23)', (tester) async {
      await pumpScreen(tester, videoId: 'vid00000001');
      final video = tester.getRect(find.byKey(const ValueKey('dictation-video')));
      final card = tester.getRect(find.ancestor(of: find.byKey(const ValueKey('dictation-play')), matching: find.byType(ClipRRect)).first);
      expect(video.width, greaterThan(0));
      expect(video.left - card.left, greaterThanOrEqualTo(22), reason: 'past the 22 px corner radius');
      expect(video.top - card.top, greaterThanOrEqualTo(22));
      expect(card.right - video.right, greaterThanOrEqualTo(22));
      expect(card.bottom - video.bottom, greaterThanOrEqualTo(22));
    });

    testWidgets('a perfect answer, then the next sentence plays at once', (tester) async {
      await pumpScreen(tester, videoId: 'vid00000001');
      final items = sentencesFromCues('vid00000001', '', videoCues());
      final first = items.firstWhere((i) => audio.log.first == 'prepare ${i.key}');
      await answer(tester, first.en.toUpperCase());
      expect(find.textContaining('Perfect'), findsOneWidget);
      await tester.tap(find.text('Next sentence'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('dictation-input')), findsOneWidget);
      expect(audio.log.where((l) => l.startsWith('prepare ')).length, 2);
      expect(audio.log.last, 'play');
    });

    testWidgets('0.75x, Replay, Show hint and the counter have full-size touch targets (QA round 5)', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpScreen(tester, serverUsed: 4, routed: true);
      expect(find.text('1 free sentence left today'), findsOneWidget);
      final chip = find.ancestor(of: find.text('Replay'), matching: find.byType(Material)).first;
      expect(tester.getSize(chip).height, 34, reason: 'drawn as before');
      expect(smallTargets(tester), isEmpty);
      await tester.tap(find.text('Show hint'));
      await tester.pumpAndSettle();
      expect(smallTargets(tester), isEmpty);
      // A touch just above the counter's text opens the limit sheet.
      await tester.tapAt(tester.getRect(find.byKey(const ValueKey('dictation-counter'))).topCenter - const Offset(0, 8));
      await tester.pumpAndSettle();
      expect(find.text('Come back tomorrow'), findsOneWidget);
      semantics.dispose();
    }, variant: phones);

    testWidgets('Free: counter at 1 left, limit sheet after the 5th sentence', (tester) async {
      await pumpScreen(tester, serverUsed: 3, routed: true);
      expect(find.text('2 free sentences left today'), findsNothing);
      final items = sentencesFromCues('vid00000001', '', videoCues());
      String current() => audio.log.lastWhere((l) => l.startsWith('prepare ')).substring('prepare '.length);

      await answer(tester, items.firstWhere((i) => i.key == current()).en);
      expect(find.text('1 free sentence left today'), findsOneWidget);
      await tester.tap(find.text('Next sentence'));
      await tester.pumpAndSettle();
      await answer(tester, 'something else entirely');
      expect(find.text('No free sentences left today'), findsOneWidget);
      expect(find.textContaining('words right'), findsOneWidget);

      await tester.tap(find.text('Next sentence'));
      await tester.pumpAndSettle();
      expect(find.text('That’s 5 dictation sentences today. Nice work!'), findsOneWidget);
      expect(find.text('5 / 5'), findsOneWidget);
      expect(find.text('Try Premium free for 7 days'), findsOneWidget);
      expect(find.text('Come back tomorrow'), findsOneWidget);
      await tester.tap(find.text('Come back tomorrow'));
      await tester.pumpAndSettle();
      // "Come back tomorrow" closes dictation (opened from a link: back to Words).
      expect(find.text('route:words'), findsOneWidget);
    });

    testWidgets('the counter is never cut off, and dismissing the limit sheet keeps the checked sentence', (tester) async {
      await tester.runAsync(loadFonts);
      await pumpScreen(tester, serverUsed: 4, routed: true);
      final items = sentencesFromCues('vid00000001', '', videoCues());
      String current() => audio.log.lastWhere((l) => l.startsWith('prepare ')).substring('prepare '.length);
      await answer(tester, items.firstWhere((i) => i.key == current()).en);
      final counter = find.byKey(const ValueKey('dictation-counter'));
      expect(tester.widget<Text>(counter).data, 'No free sentences left today');
      expect(tester.renderObject<RenderParagraph>(find.descendant(of: counter, matching: find.byType(RichText))).didExceedMaxLines, isFalse);

      await tester.tap(find.text('Next sentence'));
      await tester.pumpAndSettle();
      expect(find.text('Come back tomorrow'), findsOneWidget);
      await tester.tapAt(const Offset(195, 40)); // the barrier above the sheet
      await tester.pumpAndSettle();
      expect(find.text('route:words'), findsNothing);
      expect(find.byKey(const ValueKey('dictation-result')), findsOneWidget);
    });

    testWidgets('Back with a typed, unchecked answer asks first (round 4 #13)', (tester) async {
      await pumpScreen(tester, videoId: 'vid00000001', routed: true);
      await tester.enterText(find.byKey(const ValueKey('dictation-input')), 'trains here');
      await tester.pump();

      // System Back: the sheet asks; Cancel keeps the answer.
      expect(await tester.binding.handlePopRoute(), isTrue);
      await tester.pumpAndSettle();
      expect(find.text('Leave dictation?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('route:words'), findsNothing);
      expect(find.text('trains here'), findsOneWidget);

      // The close button asks too; Leave leaves.
      await tester.tap(find.byTooltip('End dictation'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('dictation-leave')));
      await tester.pumpAndSettle();
      expect(find.text('route:words'), findsOneWidget);
    });

    testWidgets('web: the browser\'s Back with a typed, unchecked answer asks first too (QA round 5 Android M4)', (tester) async {
      final h = FakeHistory();
      await pumpScreen(tester, videoId: 'vid00000001', routed: true, history: h);
      expect(h.index, 0, reason: 'nothing typed: Back leaves as usual');
      await tester.enterText(find.byKey(const ValueKey('dictation-input')), 'trains here');
      await tester.pump();
      expect(h.index, 1, reason: 'a typed answer arms a Back trap');

      // Back: the sheet asks instead of leaving; Cancel keeps the answer and the trap.
      h.pressBack();
      await tester.pumpAndSettle();
      expect(h.routerSaw, isEmpty);
      expect(find.text('Leave dictation?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('trains here'), findsOneWidget);
      expect(h.index, 1, reason: 'armed again for the next Back');

      // Checking the answer: nothing to lose, the extra entry goes.
      await tester.tap(find.text('Check'));
      await tester.pumpAndSettle();
      expect(h.index, 0);
      expect(h.routerSaw, isEmpty, reason: 'its own Back is hidden from the router');
      h.pressBack();
      expect(h.routerSaw, isEmpty, reason: 'first entry: nothing behind');
    });

    testWidgets('web: Back, then Leave, leaves without an entry left behind', (tester) async {
      final h = FakeHistory()
        ..entries = 2
        ..index = 1; // /words, /dictation
      await pumpScreen(tester, videoId: 'vid00000001', routed: true, history: h);
      await tester.enterText(find.byKey(const ValueKey('dictation-input')), 'trains');
      await tester.pump();
      expect(h.index, 2);
      h.pressBack();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('dictation-leave')));
      await tester.pumpAndSettle();
      expect(find.text('route:words'), findsOneWidget);
      expect(h.index, 1, reason: 'the trap\'s entry is used up; the page leaves through the router');
      expect(h.listener, isNull);
    });

    testWidgets('web: Back, then Leave in the sheet the Back opened, really leaves (QA round 6 Android N2)', (tester) async {
      final h = FakeHistory()
        ..entries = 2
        ..index = 1; // /words, /dictation
      // The app's sheets add their own Back entry, as in the app.
      await pumpScreen(tester, videoId: 'vid00000001', routed: true, history: h, observers: [PagelessRouteBackTrap(history: h)]);
      await tester.enterText(find.byKey(const ValueKey('dictation-input')), 'trains');
      await tester.pump();
      expect(h.index, 2);
      h.pressBack(); // uses up the dictation's trap; the sheet arms its own
      await tester.pumpAndSettle();
      expect(find.text('Leave dictation?'), findsOneWidget);
      expect(h.index, 2, reason: 'the sheet\'s entry');
      await tester.tap(find.byKey(const ValueKey('dictation-leave')));
      await tester.pumpAndSettle();
      expect(find.text('route:words'), findsOneWidget);
      expect(h.listener, isNull, reason: 'no trap left to swallow a Back');
    });

    testWidgets('web: the close button with the trap armed drops its entry before leaving', (tester) async {
      final h = FakeHistory()
        ..entries = 2
        ..index = 1;
      await pumpScreen(tester, videoId: 'vid00000001', routed: true, history: h);
      await tester.enterText(find.byKey(const ValueKey('dictation-input')), 'trains');
      await tester.pump();
      await tester.tap(find.byTooltip('End dictation'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('dictation-leave')));
      await tester.pumpAndSettle();
      expect(find.text('route:words'), findsOneWidget);
      expect(h.index, 1);
      expect(h.routerSaw, isEmpty);
    });

    testWidgets('web: clearing the answer disarms the trap', (tester) async {
      final h = FakeHistory();
      await pumpScreen(tester, videoId: 'vid00000001', routed: true, history: h);
      await tester.enterText(find.byKey(const ValueKey('dictation-input')), 'trains');
      await tester.pump();
      await tester.enterText(find.byKey(const ValueKey('dictation-input')), ' ');
      await tester.pump();
      expect(h.index, 0);
    });

    testWidgets('nothing typed, or already checked: leaves without asking', (tester) async {
      await pumpScreen(tester, videoId: 'vid00000001', routed: true);
      await answer(tester, 'trains here leave on time');
      await tester.tap(find.byTooltip('End dictation'));
      await tester.pumpAndSettle();
      expect(find.text('Leave dictation?'), findsNothing);
      expect(find.text('route:words'), findsOneWidget);
    });

    testWidgets('opening with nothing left shows the limit sheet', (tester) async {
      await pumpScreen(tester, serverUsed: 5);
      expect(find.text('That’s 5 dictation sentences today. Nice work!'), findsOneWidget);
    });

    testWidgets('no sentences: empty state', (tester) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final local = await freshStore();
      await tester.pumpWidget(
        harness(local: local, repo: FakeRepo(), overrides: [segmentAudioFactoryProvider.overrideWithValue(FakeAudio.new)], child: const DictationScreen()),
      );
      await tester.pumpAndSettle();
      expect(find.text('No sentences yet'), findsOneWidget);
    });

    testWidgets('saved words lead the session', (tester) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final local = await freshStore();
      final fakeAudio = FakeAudio();
      final repo = FakeRepo(subs: {'vid00000001': videoCues(), 'vid00000002': videoCues()}, sources: [card('vid00000002', 'Other')]);
      await local.setSavedWords([
        SavedWord(
          word: 'trust',
          entry: const DictEntry(lemma: 'trust', ipaUs: '', ipaUk: '', pos: 'verb', meaning: 'tin', definition: '', tip: ''),
          sentence: 'People here really trust the schedule.',
          videoId: 'vid00000001',
          at: 13,
          savedAt: DateTime(2026),
        ),
      ]);
      await tester.pumpWidget(
        harness(local: local, repo: repo, overrides: [segmentAudioFactoryProvider.overrideWithValue(() => fakeAudio)], child: const DictationScreen()),
      );
      await tester.pumpAndSettle();
      expect(fakeAudio.log.first, 'prepare vid00000001:7');
    });
  });
}
