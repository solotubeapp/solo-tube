import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/bootstrap.dart' show appRetry;
import 'package:solo_tube/core/entitlements.dart';
import 'package:solo_tube/core/events.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/core/words.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/data/repository.dart' show NotFoundException;
import 'package:solo_tube/features/share/share_card.dart';
import 'package:solo_tube/features/share/share_screen.dart';
import 'package:solo_tube/features/translate/pronouncer.dart';
import 'package:solo_tube/features/translate/word_sheet.dart';
import 'package:solo_tube/features/words/word_limit_sheet.dart';
import 'package:solo_tube/models/explain_dictation.dart';
import 'package:solo_tube/models/fsrs.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/theme/app_theme.dart';

import '../support/fake_audio.dart';
import '../support/fakes.dart';
import '../support/harness.dart' show FakePronouncer, loadFonts;

const _entry = DictEntry(
  lemma: 'commute',
  ipaUs: '/kəˈmjuːt/',
  ipaUk: '/kəˈmjuːt/ (UK)',
  pos: 'verb',
  meaning: 'đi lại hằng ngày',
  definition: '',
  tip: '',
);

class _Repo extends FakeRepo {
  _Repo([this.answer]) : super(syncs: false);

  /// Answers lookups in turn (the last one repeats); the standard entry when null.
  final List<Object>? answer;
  int lookups = 0;
  @override
  Future<DictEntry> lookup(String word, String lang, {bool audioOnly = false}) async {
    final a = answer;
    if (a == null) return _entry;
    final r = a[math.min(lookups++, a.length - 1)];
    if (r is DictEntry) return r;
    throw r;
  }
  @override
  Future<ExplainQuota> explainQuota() async => const ExplainQuota(premium: false, freeLimit: 5, freeUsed: 0);
  @override
  Future<void> sendEvents(String batchId, List<Map<String, Object?>> events) async {}
}

class _Events extends EventLogger {
  _Events(super.ref);
  final logged = <String>[];
  @override
  void log(String type, {String? videoId, String? channelId, String? surface, int? rank, String? requestId, double? positionSec, Map<String, Object?>? props}) =>
      logged.add('$type ${props?['word'] ?? ''}');
}

const _video = VideoCard(
  id: 'v1',
  title: 'Life in Tokyo',
  thumbnailUrl: '',
  durationSec: 300,
  publishedAt: null,
  level: 5,
  topicIds: [1],
  channel: ChannelRef(id: 'ch1', title: 'City Diaries', thumbnailUrl: ''),
);

class _Env {
  _Env(this.container, this.events, this.replays, this.repo);
  final ProviderContainer container;
  final _Repo repo;
  final _Events events;
  final List<int> replays;
  List<SavedWord> get words => container.read(savedWordsProvider);
}

Future<_Env> _pump(
  WidgetTester t, {
  List<SavedWord> saved = const [],
  bool offersSignIn = false,
  bool withCue = true,
  List<Object>? answer,
  String sentence = 'I hate commuting.',
  Pronouncer? pronouncer,
  Duration? Function(int, Object) retry = appRetry,
}) async {
  final repo = _Repo(answer);
  await t.runAsync(loadFonts);
  t.view.physicalSize = const Size(390, 844) * 3;
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  SharedPreferences.setMockInitialValues({});
  final local = LocalStore(await SharedPreferences.getInstance());
  if (saved.isNotEmpty) await local.setSavedWords(saved);
  late _Events events;
  final replays = <int>[];
  final container = ProviderContainer(
    retry: retry,
    overrides: [
      localStoreProvider.overrideWithValue(local),
      authServiceProvider.overrideWithValue(FakeAuth()..offersGoogle = offersSignIn),
      repositoryProvider.overrideWithValue(repo),
      pronouncerProvider.overrideWithValue(pronouncer ?? FakePronouncer()),
      fsrsSchedulerProvider.overrideWithValue(FsrsScheduler(enableFuzzing: false)),
      eventsProvider.overrideWith((ref) {
        final e = events = _Events(ref);
        ref.onDispose(e.dispose);
        return e;
      }),
    ],
  );
  addTearDown(container.dispose);
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => WordSheet(
                    word: 'commuting',
                    sentence: sentence,
                    videoId: 'v1',
                    at: 12,
                    cue: withCue ? const Cue(index: 3, start: 10, end: 14, en: 'I hate commuting.', tr: 'Tôi ghét đi làm.') : null,
                    video: withCue ? _video : null,
                    onReplay: () => replays.add(3),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('open'));
  await t.pumpAndSettle();
  container.read(eventsProvider);
  return _Env(container, events, replays, repo);
}

void main() {
  setUpAll(() {
    final dir = Directory.systemTemp.createTempSync('word_sheet_actions');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
  });

  group('a lookup that fails', () {
    DioException status(int code) => DioException(
      requestOptions: RequestOptions(path: '/dict'),
      response: Response<void>(requestOptions: RequestOptions(path: '/dict'), statusCode: code),
    );

    testWidgets('no entry yet: says so, nothing to retry', (t) async {
      final env = await _pump(t, answer: [const NotFoundException()]);
      expect(env.repo.lookups, 1);
      expect(find.text('No dictionary entry for this word yet.'), findsOneWidget);
      expect(find.text('Try again'), findsNothing);
      expect(find.text('commuting'), findsWidgets, reason: 'the header keeps the tapped word');
    });

    testWidgets('400: not a dictionary word, nothing to retry', (t) async {
      final env = await _pump(t, answer: [status(400)]);
      expect(env.repo.lookups, 1, reason: 'the app does not ask again by itself');
      expect(find.text('This isn\'t a dictionary word.'), findsOneWidget);
      expect(find.text('Try again'), findsNothing);
    });

    testWidgets('429: too many new words today, nothing to retry', (t) async {
      final env = await _pump(t, answer: [status(429)]);
      expect(env.repo.lookups, 1, reason: 'asking again would only use up more of the limit');
      expect(find.text('Too many new words looked up today. Try again later.'), findsOneWidget);
      expect(find.text('Try again'), findsNothing);
    });

    testWidgets('a network or server error offers Try again, which loads the entry', (t) async {
      // Riverpod's own retries are off here so the error stays to be seen.
      final env = await _pump(t, answer: [status(503), _entry], retry: (_, _) => null);
      expect(find.text("Couldn't load the meaning. Check your connection."), findsOneWidget);
      await t.tap(find.text('Try again'));
      await t.pumpAndSettle();
      expect(find.text('đi lại hằng ngày'), findsWidgets);
      expect(env.repo.lookups, 2);
    });
  });

  testWidgets('an entry without a lemma is spoken as the tapped word', (t) async {
    const bare = DictEntry(lemma: '', ipaUs: '', ipaUk: '', pos: 'verb', meaning: 'đi lại', definition: '', tip: '');
    final speech = FakeSpeech();
    await _pump(t, answer: [bare], pronouncer: Pronouncer(clips: FakeClips(), speech: speech));
    await t.tap(find.text('UK'));
    await t.pumpAndSettle();
    expect(speech.spoken, ['commuting uk uk']);
  });

  testWidgets('a sentence without the word shows plain', (t) async {
    await _pump(t, sentence: 'Nothing to see here.');
    final text = t.widget<Text>(find.text('Nothing to see here.'));
    expect(text.textSpan, isNull, reason: 'no highlighted span');
  });

  testWidgets('Save word saves under the lemma and logs it; Saved removes it again', (t) async {
    final env = await _pump(t);
    await t.tap(find.byKey(const ValueKey('save-word-button')));
    await t.pumpAndSettle();
    expect(env.words.single.key, 'commute');
    expect(env.words.single.word, 'commuting');
    expect(env.words.single.sentence, 'I hate commuting.');
    expect(find.text('Saved'), findsOneWidget);
    expect(env.events.logged, contains('word_save commute'));

    await t.tap(find.byKey(const ValueKey('save-word-button')));
    await t.pumpAndSettle();
    expect(env.words, isEmpty);
    expect(env.events.logged, contains('word_unsave commute'));
  });

  testWidgets('a guest who can sign in is asked once, after the first save', (t) async {
    await _pump(t, offersSignIn: true);
    await t.tap(find.byKey(const ValueKey('save-word-button')));
    await t.pumpAndSettle();
    expect(find.text('Sign in to keep your words'), findsOneWidget);
  });

  testWidgets('a full Free list opens the limit sheet and saves nothing', (t) async {
    final full = [for (var i = 0; i < FreeLimits.savedWords; i++) word('w$i')];
    final env = await _pump(t, saved: full);
    await t.tap(find.byKey(const ValueKey('save-word-button')));
    await t.pumpAndSettle();
    expect(find.byType(WordLimitSheet), findsOneWidget);
    expect(env.words, hasLength(FreeLimits.savedWords));
    expect(env.events.logged.where((e) => e.startsWith('word_save')), isEmpty);
  });

  testWidgets('share word: the card carries the lemma, meaning, sentence and video', (t) async {
    await _pump(t);
    await t.tap(find.byKey(const ValueKey('share-word')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    final data = t.widget<ShareCardScreen>(find.byType(ShareCardScreen)).data as WordCardData;
    expect(data.word, 'commute');
    expect(data.meaning, 'đi lại hằng ngày');
    expect(data.ipa, '/kəˈmjuːt/');
    expect(data.example, 'I hate commuting.');
    expect(data.videoTitle, 'Life in Tokyo');
  });

  testWidgets('share sentence: the cue with both languages and the tapped word', (t) async {
    await _pump(t);
    await t.tap(find.byTooltip('Share this sentence'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    final data = t.widget<ShareCardScreen>(find.byType(ShareCardScreen)).data as SentenceCardData;
    expect(data.en, 'I hate commuting.');
    expect(data.native, 'Tôi ghét đi làm.');
    expect(data.cue, 3);
    expect(data.startSec, 10);
    expect(data.channelTitle, 'City Diaries');
    expect(data.highlight, 'commuting');
  });

  testWidgets('no cue (a word outside a video line): no sentence to share', (t) async {
    await _pump(t, withCue: false);
    expect(find.byTooltip('Share this sentence'), findsNothing);
  });

  testWidgets('replay closes the sheet and replays the line; close just closes', (t) async {
    final env = await _pump(t);
    await t.tap(find.byTooltip('Replay this sentence'));
    await t.pumpAndSettle();
    expect(find.byType(WordSheet), findsNothing);
    expect(env.replays, [3]);

    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Close and resume video'));
    await t.pumpAndSettle();
    expect(find.byType(WordSheet), findsNothing);
    expect(env.replays, [3]);
  });
}
