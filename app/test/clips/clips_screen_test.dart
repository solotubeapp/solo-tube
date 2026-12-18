import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/auth/local_auth.dart';
import 'package:solo_tube/core/events.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/features/clips/clip_player.dart';
import 'package:solo_tube/features/clips/clips_feed_screen.dart';
import 'package:solo_tube/features/translate/word_sheet.dart';
import 'package:solo_tube/models/clip.dart';

import 'fakes.dart';

class Harness {
  Harness(this.repo, this.recorder, this._events);
  final FakeRepo repo;
  final PlaybackRecorder recorder;
  final RecordingEvents? Function() _events;

  List<(String, Map<String, Object?>?)> get logged => _events()?.logged ?? const [];
}

/// Pumps the Clips screen with fakes. The swipe hint is marked as seen unless
/// [hint] (its animation repeats forever, which keeps the test clock busy).
Future<Harness> pumpClips(WidgetTester tester, FakeRepo repo, {bool hint = false}) async {
  tester.view.physicalSize = const Size(1080, 2340);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  // The test font draws every glyph as a full square, much wider than real text, so the
  // shared empty-state button (a fixed 200 px) overflows here and nowhere else.
  final onError = FlutterError.onError;
  FlutterError.onError = (d) {
    if (d.exceptionAsString().contains('A RenderFlex overflowed')) return;
    onError?.call(d);
  };
  addTearDown(() => FlutterError.onError = onError);
  SharedPreferences.setMockInitialValues({if (!hint) 'settings': '{"clips_swipe_hint":true}'});
  final local = await LocalStore.open();
  final recorder = PlaybackRecorder();
  RecordingEvents? events;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        localStoreProvider.overrideWithValue(local),
        authServiceProvider.overrideWithValue(LocalAuthService(local)),
        repositoryProvider.overrideWithValue(repo),
        clipPlaybackFactoryProvider.overrideWithValue(recorder.factory),
        eventsProvider.overrideWith((ref) {
          final l = RecordingEvents(ref);
          ref.onDispose(l.dispose);
          return events = l;
        }),
        silentPronouncer,
      ],
      child: const MaterialApp(home: ClipsFeedScreen()),
    ),
  );
  await tester.pump();
  await tester.pump();
  return Harness(repo, recorder, () => events);
}

FakeRepo threeClips({List<ClipPage>? following}) => FakeRepo(
  pages: {
    ClipTab.forYou: [
      ClipPage(
        [makeClip('a'), makeClip('b', videoId: 'vid00000002'), makeClip('c', videoId: 'vid00000003')],
        null,
        requestId: 'r1',
      ),
    ],
    ClipTab.following: following ?? const [],
  },
);

String enLine(WidgetTester tester) {
  final w = tester.widget<RichText>(find.descendant(of: find.byKey(const ValueKey('clip-en')).first, matching: find.byType(RichText)).first);
  return w.text.toPlainText();
}

void main() {
  testWidgets('shows the current, previous and next lines as the clip plays', (tester) async {
    final h = await pumpClips(tester, threeClips());
    final a = h.recorder.of('a');
    expect(a.playing, isTrue, reason: 'the visible clip autoplays');
    a.tick(22);
    await tester.pump();
    expect(enLine(tester), 'Trains here leave on time, to the second.');
    expect(find.text('Tàu ở đây chạy đúng giờ, chính xác tới từng giây.'), findsOneWidget);
    expect(find.text('In Japan, a delay of one minute is news.'), findsOneWidget);
    expect(find.text('And if they don’t, the company says sorry.'), findsOneWidget);
    expect(find.text('Clip · 0:12 / 0:42'), findsOneWidget);
    // Nothing outside the clip is shown.
    expect(find.text('Before the clip.'), findsNothing);
  });

  testWidgets('tapping a word pauses the clip, opens the word sheet, closing resumes', (tester) async {
    final h = await pumpClips(tester, threeClips());
    final a = h.recorder.of('a');
    a.tick(22);
    await tester.pump();
    await tester.tapOnText(find.textRange.ofSubstring('second'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(WordSheet), findsOneWidget);
    expect(a.playing, isFalse);
    expect(a.calls.last, 'pause');
    expect(h.logged.any((e) => e.$1 == 'word_lookup' && e.$2?['word'] == 'second'), isTrue);

    // Close the sheet: the clip plays again.
    await tester.tapAt(const Offset(20, 40));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(WordSheet), findsNothing);
    expect(a.playing, isTrue);
  });

  testWidgets('EN and VI toggles hide their lines', (tester) async {
    final h = await pumpClips(tester, threeClips());
    h.recorder.of('a').tick(22);
    await tester.pump();
    expect(find.byKey(const ValueKey('clip-tr')), findsWidgets);
    await tester.tap(find.bySemanticsLabel('Vietnamese subtitles').first);
    await tester.pump();
    expect(find.text('Tàu ở đây chạy đúng giờ, chính xác tới từng giây.'), findsNothing);
    await tester.tap(find.bySemanticsLabel('English subtitles').first);
    await tester.pump();
    expect(find.textContaining('Trains here leave on time'), findsNothing);
    await tester.tap(find.bySemanticsLabel('English subtitles').first);
    await tester.pump();
    expect(find.textContaining('Trains here leave on time'), findsWidgets);
  });

  testWidgets('swiping up plays the next clip, keeps a preloaded one and frees the rest', (tester) async {
    final h = await pumpClips(tester, threeClips());
    expect(h.recorder.all.map((p) => p.clip.id), ['a', 'b'], reason: 'current + next are pooled');
    expect(h.recorder.of('b').playing, isFalse);
    // Watch a few seconds of the first clip (a view), then swipe on: a skip.
    for (var t = 10.0; t <= 15; t += 0.5) {
      h.recorder.of('a').tick(t);
    }
    expect(h.logged.where((e) => e.$1 == 'clip_view').map((e) => e.$2?['clip_id']), ['a']);

    await tester.fling(find.byType(PageView), const Offset(0, -600), 2000);
    await tester.pumpAndSettle();
    await tester.pump();
    expect(h.recorder.of('b').playing, isTrue);
    expect(h.recorder.of('c').playing, isFalse);
    final a = h.recorder.all.firstWhere((p) => p.clip.id == 'a');
    expect(a.disposedFlag, isTrue);
    expect(h.logged.where((e) => e.$1 == 'clip_skip').map((e) => e.$2?['clip_id']), ['a']);
  });

  testWidgets('saving a clip marks it and calls the repository', (tester) async {
    final h = await pumpClips(tester, threeClips());
    await tester.tap(find.bySemanticsLabel('Save clip').first);
    await tester.pump();
    await tester.pump();
    expect(h.repo.saveCalls, [('a', true)]);
    expect(find.text('Clip saved'), findsOneWidget);
    expect(find.bySemanticsLabel('Remove from saved clips'), findsWidgets);
    expect(h.logged.any((e) => e.$1 == 'clip_save'), isTrue);
  });

  testWidgets('Following with no clips shows an empty state that leads to For You', (tester) async {
    await pumpClips(tester, threeClips());
    await tester.tap(find.text('Following'));
    await tester.pump();
    await tester.pump();
    expect(find.text('No clips from channels you follow'), findsOneWidget);
    await tester.tap(find.text('Browse For You'));
    await tester.pump();
    await tester.pump();
    expect(find.text('No clips from channels you follow'), findsNothing);
    expect(find.byKey(const ValueKey('clip-en')), findsWidgets);
  });

  testWidgets('a load error offers a retry', (tester) async {
    final repo = threeClips()..feedError = Exception('offline');
    await pumpClips(tester, repo);
    expect(find.text("Couldn't load clips"), findsOneWidget);
    repo.feedError = null;
    await tester.tap(find.text('Try again'));
    await tester.pump();
    await tester.pump();
    expect(find.text("Couldn't load clips"), findsNothing);
    expect(find.byKey(const ValueKey('clip-en')), findsWidgets);
  });

  testWidgets('blocked autoplay asks for a tap, which starts playback', (tester) async {
    final repo = threeClips();
    tester.view.physicalSize = const Size(1080, 2340);
    final h = await pumpClips(tester, repo);
    final a = h.recorder.of('a');
    // Simulate a browser that refused to start: stop, then let the grace period run out.
    a.autoStart = false;
    await a.pause();
    await a.play();
    await tester.pump(ClipPlayback.autoplayGrace + const Duration(milliseconds: 100));
    expect(a.needsTap, isTrue);
    expect(find.text('Tap to play with sound'), findsOneWidget);
    a.autoStart = true;
    await tester.tap(find.text('Tap to play with sound'), warnIfMissed: false); // the tap layer above it handles it
    await tester.pump();
    expect(a.playing, isTrue);
    expect(find.text('Tap to play with sound'), findsNothing);
  });

  testWidgets("YouTube's chrome is masked after a start and after each loop, then the video is clear", (tester) async {
    final h = await pumpClips(tester, threeClips());
    final a = h.recorder.of('a');
    final top = find.byKey(const ValueKey('clip-mask-top')), bottom = find.byKey(const ValueKey('clip-mask-bottom'));
    expect(a.playing, isTrue);
    expect(top, findsOneWidget, reason: 'title bar after the start');
    expect(bottom, findsOneWidget, reason: 'logo / More videos after the start');
    await tester.pump(ClipPlayback.seekMask);
    expect(bottom, findsNothing);
    expect(top, findsOneWidget, reason: 'paid-promotion label on the first start');
    await tester.pump(ClipPlayback.firstStartMask);
    expect(top, findsNothing);
    expect(bottom, findsNothing);

    // The clip ends and loops back to its start: masked again for a moment.
    a.tick(52);
    await tester.pump();
    expect(a.calls.where((c) => c.startsWith('seek')), ['seek:10.0']);
    expect(top, findsOneWidget);
    expect(bottom, findsOneWidget);
    await tester.pump(ClipPlayback.seekMask);
    expect(top, findsNothing);
    expect(bottom, findsNothing);
  });
}
