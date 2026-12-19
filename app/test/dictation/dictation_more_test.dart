// Dictation: the limit sheet's ways out (Premium, review words) and opening it from
// an entry point, a failed or empty list, Replay and the keyboard's Done, the web's
// focus hand-over after a turn, sentence building corners, the hidden player's
// races, and completions the server refuses.
import 'package:dio/dio.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/features/dictation/checker.dart';
import 'package:solo_tube/features/dictation/dictation_audio.dart';
import 'package:solo_tube/features/dictation/dictation_controller.dart';
import 'package:solo_tube/features/dictation/dictation_items.dart';
import 'package:solo_tube/features/dictation/dictation_screen.dart';
import 'package:solo_tube/models/explain_dictation.dart';
import 'package:solo_tube/models/fsrs.dart';
import 'package:solo_tube/models/models.dart';

import '../support/dictation_fakes.dart';
import '../support/fake_browser.dart';
import '../support/fake_embed.dart';
import 'dictation_test.dart' show card, videoCues;

/// A repository whose subtitles call fails outright (not as a failed future).
class _BrokenRepo extends FakeRepo {
  @override
  Future<List<Cue>> subtitles(String id, String lang) => throw StateError('broken');
}

/// Completions the server answers with [doneError].
class _RefusingRepo extends FakeRepo {
  Object? doneError;
  @override
  Future<DictationDay> dictationDone(String day, String key, int correct, int total) async {
    if (doneError != null) throw doneError!;
    return super.dictationDone(day, key, correct, total);
  }
}

/// A saved word whose review is due at [due] (by default far ahead: not due).
SavedWord _saved(String w, {DateTime? due}) => SavedWord(
  word: w,
  entry: DictEntry(lemma: w, ipaUs: '', ipaUk: '', pos: 'noun', meaning: 'x', definition: '', tip: ''),
  sentence: 'People here really trust the schedule.',
  videoId: 'vid00000001',
  at: 13,
  savedAt: DateTime(2026),
  card: FsrsCard(due: (due ?? DateTime(2100)).toUtc()),
);

void main() {
  setUpAll(loadAppFonts);

  Future<(FakeRepo, FakeAudio)> pumpScreen(WidgetTester tester, {FakeRepo? repo, LocalStore? local, int serverUsed = 0, String? videoId = 'vid00000001'}) async {
    tester.view.physicalSize = const Size(390, 844) * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final r = (repo ?? FakeRepo(subs: {'vid00000001': videoCues()}, sources: [card('vid00000001', 'Trains')]))..serverUsed = serverUsed;
    final audio = FakeAudio();
    await tester.pumpWidget(
      harness(
        local: local ?? await freshStore(),
        repo: r,
        overrides: [segmentAudioFactoryProvider.overrideWithValue(() => audio), dictationClockProvider.overrideWithValue(() => DateTime(2026, 12, 18, 9))],
        child: DictationScreen(videoId: videoId),
        routed: true,
      ),
    );
    await tester.pumpAndSettle();
    return (r, audio);
  }

  group('the limit sheet', () {
    testWidgets('Try Premium opens Premium for unlimited dictation', (tester) async {
      await pumpScreen(tester, serverUsed: 5);
      await tester.tap(find.text('Try Premium free for 7 days'));
      await tester.pumpAndSettle();
      expect(find.text('route:premium Unlimited dictation'), findsOneWidget);
    });

    for (final (label, words, subtitle) in [
      ('one saved word', [_saved('trust')], '1 saved word'),
      ('saved words', [_saved('trust'), _saved('late')], '2 saved words'),
      ('one due', [_saved('trust', due: DateTime(2020))], '1 word ready to review'),
      ('several due', [_saved('trust', due: DateTime(2020)), _saved('late', due: DateTime(2020))], '2 words ready to review'),
    ]) {
      testWidgets('review instead, $label: "$subtitle", opens Words', (tester) async {
        final local = await freshStore();
        await local.setSavedWords(words);
        await pumpScreen(tester, serverUsed: 5, local: local);
        expect(find.text(subtitle), findsOneWidget);
        await tester.tap(find.text('Review your words instead'));
        await tester.pumpAndSettle();
        expect(find.text('route:words'), findsOneWidget);
      });
    }

    testWidgets('an entry point with nothing left opens the sheet, not dictation', (tester) async {
      tester.view.physicalSize = const Size(390, 844) * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final repo = FakeRepo()..serverUsed = 5;
      await tester.pumpWidget(
        harness(
          local: await freshStore(),
          repo: repo,
          overrides: [dictationClockProvider.overrideWithValue(() => DateTime(2026, 12, 18, 9))],
          child: Consumer(
            builder: (context, ref, _) => Scaffold(
              body: TextButton(onPressed: () => openDictation(context, ref), child: const Text('Dictation')),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Dictation'));
      await tester.pumpAndSettle();
      expect(find.text('That’s 5 dictation sentences today. Nice work!'), findsOneWidget);
    });
  });

  group('screen', () {
    testWidgets('sentences that can\'t be loaded: a message with Try again', (tester) async {
      final repo = _BrokenRepo();
      await pumpScreen(tester, repo: repo);
      expect(find.text('Couldn’t load sentences'), findsOneWidget);
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('Couldn’t load sentences'), findsOneWidget, reason: 'asked again, still broken');
    });

    testWidgets('no sentences: Find a video goes Home', (tester) async {
      await pumpScreen(tester, repo: FakeRepo(), videoId: null);
      await tester.tap(find.text('Find a video'));
      await tester.pumpAndSettle();
      expect(find.text('route:home'), findsOneWidget);
    });

    testWidgets('Replay plays the sentence again; Done on the keyboard checks the answer', (tester) async {
      final (_, audio) = await pumpScreen(tester);
      await tester.tap(find.text('Replay'));
      await tester.pump();
      expect(audio.log.last, 'play');
      await tester.enterText(find.byKey(const ValueKey('dictation-input')), 'trains here leave on time');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.textContaining('words right'), findsOneWidget);
    });

    testWidgets('web: after a turn the focused field asks the browser for focus again', (tester) async {
      useWeb();
      await pumpScreen(tester);
      final input = find.byKey(const ValueKey('dictation-input'));
      await tester.tap(input);
      await tester.pump();
      bool focused() => tester.widget<EditableText>(find.descendant(of: input, matching: find.byType(EditableText))).focusNode.hasFocus;
      expect(focused(), isTrue);
      final node = tester.widget<EditableText>(find.descendant(of: input, matching: find.byType(EditableText))).focusNode;
      final seen = <bool>[];
      node.addListener(() => seen.add(node.hasFocus));
      (tester.state(find.byType(DictationScreen)) as dynamic).refocusAfterTurn();
      await tester.pump();
      await tester.pump();
      expect(seen, [false, true], reason: 'handed back, then asked for again on the next frame');
      expect(focused(), isTrue);
    });
  });

  group('sentences from subtitles', () {
    Cue c(int i, double s, double e, String en) => Cue(index: i, start: s, end: e, en: en, tr: '');

    test('an empty line ends a sentence; a line after an unfinished one is mid-sentence', () {
      final s = sentencesFromCues('v', 't', [
        c(1, 0, 2, 'This sentence never'),
        c(2, 2, 3, ''),
        c(3, 3, 5, 'goes on after the gap.'),
        c(4, 5, 7, 'A fresh start is fine here.'),
      ]);
      expect(s.map((i) => i.en), ['goes on after the gap.', 'A fresh start is fine here.'], reason: 'the cut-off start is not glued to the next line');
    });

    test('a sentence that runs too long without an end is dropped, and so is its lower-case rest', () {
      final s = sentencesFromCues('v', 't', [
        c(1, 0, 4, 'One two three four five six seven eight'),
        c(2, 4, 8, 'nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen'),
        c(3, 8, 10, 'and then it ends.'),
        c(4, 10, 12, 'This short one stays.'),
      ]);
      expect(s.map((i) => i.en), ['This short one stays.']);
    });

    test('copyWith marks a sentence as from a saved word', () {
      const i = DictationItem(videoId: 'v', videoTitle: 't', cue: 1, start: 0, end: 1, en: 'a b c d', tr: '');
      expect(i.copyWith(fromSavedWord: true).fromSavedWord, isTrue);
      expect(i.copyWith(videoTitle: 'u').videoTitle, 'u');
    });
  });

  group('the hidden player', () {
    DictationItem item(String video, int cue, double start, double end) =>
        DictationItem(videoId: video, videoTitle: '', cue: cue, start: start, end: end, en: 'Line $cue.', tr: '');

    test('Play right after Next, while the last sentence is still stopping, loads the new video', () {
      fakeAsync((async) {
        final embed = FakeEmbed();
        final audio = YoutubeSegmentAudio(embed: embed);
        audio.prepare(item('v1', 1, 10, 12));
        async.flushMicrotasks();
        audio.play();
        async.flushMicrotasks();
        audio.prepare(item('v2', 4, 30, 33)); // pauses v1 first
        audio.play();
        async.flushMicrotasks();
        expect(embed.log, contains('load v2 29.85'));
        audio.dispose();
      });
    });

    test('Stop pauses a playing sentence; 0.75x is remembered; the view is the player\'s', () {
      fakeAsync((async) {
        final embed = FakeEmbed();
        final audio = YoutubeSegmentAudio(embed: embed);
        audio.prepare(item('v1', 1, 10, 12));
        audio.play();
        async.flushMicrotasks();
        expect(audio.playing, isTrue);
        audio.stop();
        async.flushMicrotasks();
        expect(audio.playing, isFalse);
        expect(embed.log.last, 'pause');
        audio.setSlow(true);
        expect(audio.slow, isTrue);
        expect(audio.view(), isA<ColoredBox>());
        audio.dispose();
      });
    });
  });

  group('completions the server refuses', () {
    Future<(ProviderContainer, _RefusingRepo)> container() async {
      final repo = _RefusingRepo();
      final local = await freshStore();
      final c = ProviderContainer(
        overrides: [
          localStoreProvider.overrideWithValue(local),
          repositoryProvider.overrideWithValue(repo),
          authServiceProvider.overrideWithValue(FakeAuth()),
          dictationClockProvider.overrideWithValue(() => DateTime(2026, 12, 18, 9)),
        ],
      );
      addTearDown(c.dispose);
      return (c, repo);
    }

    const it = DictationItem(videoId: 'vid00000001', videoTitle: '', cue: 1, start: 0, end: 1, en: 'a b c d', tr: '');
    const r = DictationResult([], right: 3, total: 4);
    List<Object?> pending(ProviderContainer c) => c.read(localStoreProvider).dictationState['pending'] as List? ?? const [];
    DioException status(int code) =>
        DioException(requestOptions: RequestOptions(path: '/x'), response: Response(requestOptions: RequestOptions(path: '/x'), statusCode: code));

    test('another device used today\'s sentences: the server\'s count wins and the completion is done', () async {
      final (c, repo) = await container();
      repo.doneError = const DictationLimitException(DictationDay(day: '2026-12-18', used: 5, limit: 5, premium: false));
      await c.read(dictationQuotaProvider.notifier).complete(it, r);
      await pumpEventQueue();
      expect(c.read(dictationQuotaProvider).used, 5);
      expect(pending(c), isEmpty);
    });

    test('a 4xx is never taken: dropped', () async {
      final (c, repo) = await container();
      repo.doneError = status(422);
      await c.read(dictationQuotaProvider.notifier).complete(it, r);
      await pumpEventQueue();
      expect(pending(c), isEmpty);
    });

    test('server trouble (5xx): kept for later', () async {
      final (c, repo) = await container();
      repo.doneError = status(503);
      await c.read(dictationQuotaProvider.notifier).complete(it, r);
      await pumpEventQueue();
      expect(pending(c), hasLength(1));
    });
  });
}
