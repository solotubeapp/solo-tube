import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/widgets/common.dart' show ChoiceSemantics;
import 'package:solo_tube/auth/local_auth.dart';
import 'package:solo_tube/core/connectivity.dart';
import 'package:solo_tube/core/events.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/features/clips/clip_player.dart';
import 'package:solo_tube/features/clips/clip_logic.dart';
import 'package:solo_tube/features/clips/clip_text.dart';
import 'package:solo_tube/features/clips/clip_view.dart';
import 'package:solo_tube/features/clips/clips_feed_screen.dart';
import 'package:solo_tube/features/share/share_card.dart';
import 'package:solo_tube/features/shell/main_shell.dart';
import 'package:solo_tube/features/translate/word_sheet.dart';
import 'package:solo_tube/models/level.dart';
import 'package:solo_tube/models/clip.dart';
import 'package:solo_tube/widgets/sheets.dart' show SheetRoom;

import '../support/harness.dart' show loadFonts;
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
Future<Harness> pumpClips(
  WidgetTester tester,
  FakeRepo repo, {
  bool hint = false,
  bool shell = false,
  Map<String, Object> settings = const {},
  List<Override> overrides = const [],
  Size size = const Size(360, 780),
  String location = '/clips',
  void Function(GoRouter router)? onRouter,
}) async {
  tester.view.physicalSize = size * 3;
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
  SharedPreferences.setMockInitialValues({
    'settings': jsonEncode({if (!hint) 'clips_swipe_hint': true, ...settings}),
  });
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
        ...overrides,
      ],
      child: shell
          // The Clips tab inside the real tab shell.
          ? MaterialApp.router(routerConfig: _shellRouter(location, onRouter))
          : const MaterialApp(home: ClipsFeedScreen()),
    ),
  );
  await tester.pump();
  await tester.pump();
  return Harness(repo, recorder, () => events);
}

GoRouter _shellRouter(String location, void Function(GoRouter router)? onRouter) {
  final router = GoRouter(
    initialLocation: location,
    routes: [
      GoRoute(path: '/watch/:id', builder: (_, s) => Text('route:watch ${s.pathParameters['id']} t=${s.uri.queryParameters['t']}')),
      StatefulShellRoute.indexedStack(
        builder: (_, _, shell) => MainShell(shell: shell),
        branches: [
          StatefulShellBranch(
            routes: [GoRoute(path: '/home', builder: (_, _) => const Text('route:home'))],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/clips',
                builder: (_, s) => ClipsFeedScreen(linkedClip: s.uri.queryParameters['c']),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [GoRoute(path: '/words', builder: (_, _) => const Text('route:words'))],
          ),
          StatefulShellBranch(
            routes: [GoRoute(path: '/profile', builder: (_, _) => const Text('route:profile'))],
          ),
        ],
      ),
    ],
  );
  onRouter?.call(router);
  return router;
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

  testWidgets('the For You and Following tabs are 48 px to touch (QA round 7 Android L4: 61x47, 76x47)', (tester) async {
    await pumpClips(tester, threeClips());
    for (final label in ['For You', 'Following']) {
      final text = find.text(label);
      final area = tester.getRect(find.ancestor(of: text, matching: find.byType(GestureDetector)).first);
      expect(area.height, greaterThanOrEqualTo(48), reason: label);
      expect(area.width, greaterThanOrEqualTo(48), reason: label);
      expect(area.center.dy, closeTo(tester.getRect(find.ancestor(of: text, matching: find.byType(Container)).first).center.dy, 0.5), reason: '$label: the label stays centered');
    }
    await tester.tapAt(tester.getRect(find.text('Following')).topCenter - const Offset(0, 7));
    await tester.pump();
    expect(find.byWidgetPredicate((w) => w is ChoiceSemantics && w.selected), findsOneWidget);
    final selected = tester.widget<ChoiceSemantics>(find.ancestor(of: find.text('Following'), matching: find.byType(ChoiceSemantics)));
    expect(selected.selected, isTrue, reason: 'a tap above the word switches tabs');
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

  group('the address names the clip on screen (QA round 4 #22)', () {
    testWidgets('/clips?c=<id> follows the swipes', (tester) async {
      late GoRouter router;
      await pumpClips(tester, threeClips(), shell: true, onRouter: (r) => router = r);
      await tester.pumpAndSettle();
      expect(router.routerDelegate.currentConfiguration.uri.toString(), '/clips?c=a');
      await tester.fling(find.byType(PageView), const Offset(0, -600), 2000);
      await tester.pumpAndSettle();
      expect(router.routerDelegate.currentConfiguration.uri.toString(), '/clips?c=b');
      // Another tab: the address is that tab's, not rewritten by Clips.
      router.go('/home');
      await tester.pumpAndSettle();
      expect(router.routerDelegate.currentConfiguration.uri.toString(), '/home');
    });

    testWidgets('a reloaded /clips?c=<id> opens that clip', (tester) async {
      final repo = threeClips()..clipsById['shared'] = makeClip('shared', videoId: 'vid00000009');
      late GoRouter router;
      await pumpClips(tester, repo, shell: true, location: '/clips?c=shared', onRouter: (r) => router = r);
      await tester.pumpAndSettle();
      final pager = tester.state(find.byType(ClipsPager));
      expect(find.descendant(of: find.byWidget(pager.widget), matching: find.byKey(const ValueKey('shared'))), findsOneWidget);
      expect(router.routerDelegate.currentConfiguration.uri.toString(), '/clips?c=shared');
    });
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

  for (final size in const [Size(412, 839), Size(375, 553), Size(320, 568)]) {
    testWidgets('"Clip saved" floats over the video, not over Watch full video (QA round 5 L8), ${size.width.toInt()}x${size.height.toInt()}', (tester) async {
      await tester.runAsync(loadFonts);
      await pumpClips(tester, threeClips(), shell: true, size: size);
      await tester.pumpAndSettle();
      final handle = tester.ensureSemantics();
      final watchFull = tester.getRect(find.bySemanticsLabel(RegExp('^Watch full video')).first);
      final controls = tester.getRect(find.bySemanticsLabel('Replay clip').first);
      final video = tester.getRect(find.byType(AspectRatio).first);
      await tester.tap(find.bySemanticsLabel('Save clip').first);
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      final toast = tester.getRect(find.descendant(of: find.byType(SnackBar), matching: find.byType(Material)).first);
      expect(toast.bottom, lessThanOrEqualTo(video.bottom), reason: 'over the video');
      expect(toast.top, greaterThanOrEqualTo(video.top));
      expect(toast.overlaps(watchFull), isFalse);
      expect(toast.overlaps(controls), isFalse);
      handle.dispose();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing, reason: 'gone after 2 s');
    });
  }

  for (final size in const [Size(640, 360), Size(844, 390)]) {
    testWidgets('side by side, "Clip saved" stays over the video, clear of the controls beside it (QA round 6 Android L3), ${size.width.toInt()}x${size.height.toInt()}', (tester) async {
      await tester.runAsync(loadFonts);
      await pumpClips(tester, threeClips(), shell: true, size: size);
      await tester.pumpAndSettle();
      final handle = tester.ensureSemantics();
      final video = tester.getRect(find.byType(AspectRatio).first);
      final controls = [
        for (final label in ['Replay clip', 'Playback speed', 'English subtitles', 'Save clip', 'Share clip'])
          tester.getRect(find.bySemanticsLabel(label).first),
      ];
      await tester.tap(find.bySemanticsLabel('Save clip').first);
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      final toast = tester.getRect(find.descendant(of: find.byType(SnackBar), matching: find.byType(Material)).first);
      expect(toast.left, greaterThanOrEqualTo(video.left));
      expect(toast.right, lessThanOrEqualTo(video.right));
      expect(toast.bottom, lessThanOrEqualTo(video.bottom));
      for (final c in controls) {
        expect(toast.overlaps(c), isFalse, reason: 'covers a control at $c');
      }
      handle.dispose();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    });
  }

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

  testWidgets('offline: says so, then reloads on its own once the network is back', (tester) async {
    final repo = threeClips()
      ..feedError = DioException(
        type: DioExceptionType.connectionError,
        requestOptions: RequestOptions(path: '/clips'),
      );
    var reachable = false;
    await pumpClips(tester, repo, overrides: [networkProbeProvider.overrideWithValue(() async => reachable)]);
    expect(find.text('You’re offline'), findsOneWidget);
    expect(find.text("Couldn't load clips"), findsNothing);
    final c = ProviderScope.containerOf(tester.element(find.byType(ClipsFeedScreen)));
    expect(c.read(networkStatusProvider).online, isFalse, reason: 'the failed load put the app offline');

    // Back online (the browser's online event probes the server): no tap needed.
    repo.feedError = null;
    reachable = true;
    await c.read(networkStatusProvider.notifier).retry();
    await tester.pump();
    await tester.pump();
    expect(find.text('You’re offline'), findsNothing);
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

  testWidgets('no black bands over the clip: the app hides YouTube UI inside the frame', (tester) async {
    final h = await pumpClips(tester, threeClips());
    final a = h.recorder.of('a');
    expect(a.playing, isTrue);
    expect(find.byKey(const ValueKey('clip-mask-top')), findsNothing);
    expect(find.byKey(const ValueKey('clip-mask-bottom')), findsNothing);
    expect(find.byKey(const ValueKey('clip-centre-button')), findsNothing, reason: 'nothing covers the playing video in the app');
    a.tick(52);
    await tester.pump();
    expect(find.byKey(const ValueKey('clip-centre-button')), findsNothing);
  });

  testWidgets("on the web our opaque centre button covers YouTube's centre control after a start and each loop", (tester) async {
    ClipPlayback.web = true;
    addTearDown(() => ClipPlayback.web = kIsWeb);
    final h = await pumpClips(tester, threeClips());
    final a = h.recorder.of('a');
    final centre = find.byKey(const ValueKey('clip-centre-button'));
    expect(a.playing, isTrue);
    expect(centre, findsOneWidget);
    expect(find.byKey(const ValueKey('clip-mask-top')), findsNothing);
    await tester.pump(ClipPlayback.centreShow);
    expect(centre, findsNothing);

    a.tick(52);
    await tester.pump();
    expect(a.calls.where((c) => c.startsWith('seek')), ['seek:10.0']);
    expect(centre, findsOneWidget);
    await tester.pump(ClipPlayback.centreShow);
    expect(centre, findsNothing);
  });

  testWidgets('in the tab shell, the word sheet and the speed sheet cover the tab bar', (tester) async {
    final h = await pumpClips(tester, threeClips(), shell: true);
    final screen = tester.getSize(find.byType(MaterialApp));
    h.recorder.of('a').tick(22);
    await tester.pump();
    await tester.tapOnText(find.textRange.ofSubstring('second'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.getRect(find.byType(WordSheet)).bottom, screen.height, reason: 'on the root navigator, over the tab bar');
    await tester.tapAt(const Offset(20, 40));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await tester.tap(find.bySemanticsLabel('Playback speed').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('1.5x'), findsOneWidget);
    expect(tester.getRect(find.text('2x')).bottom, greaterThan(screen.height - 70), reason: 'the last speed sits where the tab bar was');
    expect(tester.getRect(find.text('2x')).bottom, lessThan(screen.height - 20), reason: 'clear of the bottom edge (QA round 4 #10)');
    await tester.tap(find.text('1.25x'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(h.recorder.of('a').calls, contains('rate:1.25'));
  });

  testWidgets('with EN and VI both off, no subtitle text is left (not even the dim lines)', (tester) async {
    final h = await pumpClips(tester, threeClips());
    h.recorder.of('a').tick(22);
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('English subtitles').first);
    await tester.pump();
    expect(find.text('Và nếu không, công ty sẽ xin lỗi.'), findsOneWidget, reason: 'EN off: the context lines follow VI');
    await tester.tap(find.bySemanticsLabel('Vietnamese subtitles').first);
    await tester.pump();
    for (final key in ['clip-prev', 'clip-en', 'clip-tr', 'clip-next']) {
      expect(find.byKey(ValueKey(key)), findsNothing, reason: key);
    }
    expect(find.byKey(const ValueKey('clip-subs-off')), findsWidgets);
  });

  testWidgets('the subtitle size setting (S / M / L) sizes the clip text too', (tester) async {
    final h = await pumpClips(tester, threeClips(), settings: {'sub_size': 1.2});
    h.recorder.of('a').tick(22);
    await tester.pump();
    final en = tester.widget<RichText>(find.descendant(of: find.byKey(const ValueKey('clip-en')).first, matching: find.byType(RichText)).first);
    expect(en.text.style!.fontSize, closeTo(21 * 1.2, 0.01));
    expect(tester.widget<Text>(find.byKey(const ValueKey('clip-tr')).first).style!.fontSize, closeTo(17 * 1.2, 0.01));
  });

  testWidgets('a long channel name uses the room up to the Follow button', (tester) async {
    final repo = FakeRepo(
      pages: {
        ClipTab.forYou: [
          ClipPage(
            [makeClip('a', channel: 'UClong0000000000000000001', channelTitle: 'CNBC International TV')],
            null,
            requestId: 'r1',
          ),
        ],
        ClipTab.following: const [],
      },
    );
    await pumpClips(tester, repo);
    final chip = tester.getRect(find.text(cefrOf(7)).first);
    final follow = tester.getRect(find.widgetWithText(FilledButton, 'Follow').first);
    expect(follow.left - chip.right, lessThan(20), reason: 'no empty half-row between the name and Follow (8 px gap + the chip padding)');
  });

  testWidgets('the swipe hint sits on the video, clear of the EN / VI controls', (tester) async {
    await pumpClips(tester, threeClips(), hint: true);
    await tester.pump(const Duration(milliseconds: 100));
    final hint = tester.getRect(find.text('Swipe up for next'));
    final video = tester.getRect(find.byType(AspectRatio).first);
    expect(hint.bottom, lessThanOrEqualTo(video.bottom));
    expect(hint.top, greaterThan(video.top));
    expect(hint.overlaps(tester.getRect(find.bySemanticsLabel('English subtitles').first)), isFalse);
  });

  testWidgets('Share opens the clip\'s story card, whose link opens the clip itself', (tester) async {
    await pumpClips(tester, threeClips());
    await tester.tap(find.bySemanticsLabel('Share clip').first);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(tester.takeException(), isNull);
    expect(find.text('Share'), findsWidgets);
    final link = tester.widget<Text>(find.byKey(const ValueKey('share-card-link')));
    expect(link.data, 'solotube-preview.web.app/clip/a', reason: 'a shared clip opens in Clips (QA: it used to open the full video)');
    expect(find.descendant(of: find.byType(ShareCard), matching: find.text('Clip a')), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('share-card-link')), findsNothing);
  });

  group('small iPhones: the current EN and VI lines are always whole (QA round 4 #1)', () {
    for (final size in const [Size(375, 553), Size(320, 568), Size(375, 667), Size(390, 844)]) {
      testWidgets('${size.width.toInt()}x${size.height.toInt()} in the tab shell', (tester) async {
        await tester.runAsync(loadFonts); // real Inter: the test font is twice as wide
        final h = await pumpClips(tester, threeClips(), shell: true, size: size);
        await tester.pumpAndSettle();
        final controls = tester.getRect(find.bySemanticsLabel('Replay clip').first);
        final video = tester.getRect(find.byType(AspectRatio).first);
        for (final t in [0.0, 8.0, 22.0]) {
          h.recorder.of('a').tick(t);
          await tester.pump();
          final en = tester.getRect(find.byKey(const ValueKey('clip-en')).first);
          final tr = tester.getRect(find.byKey(const ValueKey('clip-tr')).first);
          expect(en.top, greaterThanOrEqualTo(video.bottom), reason: 'at $t s');
          expect(tr.top, greaterThan(en.bottom), reason: 'at $t s');
          expect(tr.bottom, lessThanOrEqualTo(controls.top), reason: 'the Vietnamese line is not cut at $t s');
        }
        expect(video.height, greaterThanOrEqualTo(size.width * 9 / 16 * ClipLayout.minVideoFactor - 0.5));
        if (size.height >= 800) expect(video.width, closeTo(size.width, 0.5), reason: 'tall phones keep the full-width video');
      });
    }

    testWidgets('the controls have full-size touch targets, the chips stay 36 px', (tester) async {
      await pumpClips(tester, threeClips(), size: const Size(375, 553));
      final handle = tester.ensureSemantics();
      for (final label in ['Replay clip', 'Playback speed', 'English subtitles', 'Save clip', 'Share clip', 'Follow']) {
        final r = tester.getRect(find.bySemanticsLabel(label).first);
        expect(r.height, greaterThanOrEqualTo(44), reason: label);
        if (label != 'Follow') expect(r.width, greaterThanOrEqualTo(44), reason: label);
      }
      expect(tester.getRect(find.bySemanticsLabel(RegExp('^Watch full video'))).height, greaterThanOrEqualTo(44));
      handle.dispose();
    });
  });

  group('FitColumn: the dim lines go before anything is cut', () {
    final clip = makeClip('a');
    final window = ClipWindow(clip, track);
    Future<void> pumpLines(WidgetTester tester, double height) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 360,
              height: height,
              child: Align(
                alignment: Alignment.topLeft,
                child: ClipLines(window: window, position: ValueNotifier(22), showEn: true, showTr: true, savedWords: const {}, onWord: (_, _, _) {}),
              ),
            ),
          ),
        ),
      );
    }

    // A left-out line stays in the widget tree but is not painted or read out:
    // look for it in the semantics tree screen readers get.
    bool shown(WidgetTester tester, String text) {
      var found = false;
      bool visit(SemanticsNode n) {
        if (n.label == text) found = true;
        n.visitChildren(visit);
        return !found;
      }

      final root =
          tester.binding.rootPipelineOwner.semanticsOwner?.rootSemanticsNode ??
          RendererBinding.instance.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!;
      visit(root);
      return found;
    }

    testWidgets('room for everything: previous, current and next', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpLines(tester, 2000);
      expect(shown(tester, 'In Japan, a delay of one minute is news.'), isTrue);
      expect(shown(tester, 'And if they don’t, the company says sorry.'), isTrue);
      handle.dispose();
    });

    testWidgets('a little short: the previous line goes first, the next line stays whole', (tester) async {
      await pumpLines(tester, 2000);
      final full = tester.getSize(find.byType(FitColumn)).height;
      final prev = tester.getSize(find.byKey(const ValueKey('clip-prev'))).height + 14;
      await pumpLines(tester, full - 1);
      expect(tester.getSize(find.byType(FitColumn)).height, closeTo(full - prev, 0.5));
      final next = tester.getRect(find.byKey(const ValueKey('clip-next')));
      expect(next.bottom, lessThanOrEqualTo(full - 1));
      final handle = tester.ensureSemantics();
      await tester.pump();
      expect(shown(tester, 'In Japan, a delay of one minute is news.'), isFalse);
      expect(shown(tester, 'And if they don’t, the company says sorry.'), isTrue);
      handle.dispose();
    });

    testWidgets('very short: only the current line', (tester) async {
      await pumpLines(tester, 2000);
      final en = tester.getSize(find.byKey(const ValueKey('clip-en'))).height;
      final tr = tester.getSize(find.byKey(const ValueKey('clip-tr'))).height;
      await pumpLines(tester, en + tr + 6 + 10);
      expect(tester.getSize(find.byType(FitColumn)).height, closeTo(en + tr + 6, 0.5));
      final handle = tester.ensureSemantics();
      await tester.pump();
      expect(shown(tester, 'In Japan, a delay of one minute is news.'), isFalse);
      expect(shown(tester, 'And if they don’t, the company says sorry.'), isFalse);
      handle.dispose();
    });
  });

  group('a phone held sideways (QA round 5 iPhone M2)', () {
    const sideways = Size(844, 390);

    for (final size in const [sideways, Size(667, 375)]) {
      testWidgets('${size.width.toInt()}x${size.height.toInt()}: every playback speed in view, no scrolling (QA round 6 iPhone L1)', (tester) async {
        final h = await pumpClips(tester, threeClips(), size: size);
        await tester.pumpAndSettle();
        await tester.tap(find.bySemanticsLabel('Playback speed').first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byKey(const ValueKey('speed-chips')), findsOneWidget);
        for (final r in ['0.5x', '0.75x', '1x', '1.25x', '1.5x', '2x']) {
          final rect = tester.getRect(find.descendant(of: find.byType(ChoiceChip), matching: find.text(r)));
          expect(rect.bottom, lessThanOrEqualTo(size.height - 20), reason: '$r is cut');
        }
        await tester.tap(find.text('2x'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(h.recorder.of('a').calls, contains('rate:2.0'));
      });
    }

    for (final size in const [sideways, Size(667, 375)]) {
      testWidgets('${size.width.toInt()}x${size.height.toInt()}: the video and channel on the left; the lines and controls beside them, above the tab bar', (
        tester,
      ) async {
        await tester.runAsync(loadFonts);
        final h = await pumpClips(tester, threeClips(), shell: true, size: size);
        await tester.pumpAndSettle();
        final video = tester.getRect(find.byType(AspectRatio).first);
        expect(video.left, 0);
        expect(video.width, lessThanOrEqualTo(size.width / 2 + 0.5));
        final tabBar = tester.getRect(find.text('Clips').last);
        final controls = tester.getRect(find.bySemanticsLabel('Replay clip').first);
        final follow = tester.getRect(find.widgetWithText(FilledButton, 'Follow').first);
        final watch = tester.getRect(find.bySemanticsLabel(RegExp('^Watch full video')));
        expect(controls.left, greaterThanOrEqualTo(video.right));
        expect(follow.top, greaterThanOrEqualTo(video.bottom), reason: 'the channel sits under the video');
        expect(follow.right, lessThanOrEqualTo(video.right));
        expect(watch.left, greaterThanOrEqualTo(video.right));
        expect(watch.top, greaterThanOrEqualTo(controls.bottom));
        for (final r in [follow, watch]) {
          expect(r.bottom, lessThanOrEqualTo(tabBar.top), reason: 'nothing is cut by the tab bar');
        }
        for (final t in [0.0, 8.0, 22.0]) {
          h.recorder.of('a').tick(t);
          await tester.pump();
          final en = tester.getRect(find.byKey(const ValueKey('clip-en')).first);
          final tr = tester.getRect(find.byKey(const ValueKey('clip-tr')).first);
          expect(en.left, greaterThanOrEqualTo(video.right), reason: 'at $t s');
          expect(en.height, greaterThan(0), reason: 'the captions are shown at $t s');
          expect(tr.bottom, lessThanOrEqualTo(controls.top), reason: 'the Vietnamese line is not cut at $t s');
        }
      });
    }

    testWidgets('turning the phone keeps the clip\'s player: its view is moved, not built again (QA round 6 iPhone H1)', (tester) async {
      final h = await pumpClips(tester, threeClips(), size: const Size(390, 844));
      final a = h.recorder.of('a');
      a.tick(18);
      final video = tester.element(find.byKey(const ValueKey('video-a')));
      tester.view.physicalSize = sideways * 3;
      await tester.pump();
      await tester.pump();
      expect(tester.element(find.byKey(const ValueKey('video-a'))), same(video), reason: 'the same player, side by side');
      expect(tester.getRect(find.byKey(const ValueKey('video-a'))).left, 0);
      tester.view.physicalSize = const Size(390, 844) * 3;
      await tester.pump();
      await tester.pump();
      expect(tester.element(find.byKey(const ValueKey('video-a'))), same(video), reason: 'and back');
      expect(a.playing, isTrue);
      expect(h.recorder.all.where((p) => p.clip.id == 'a'), hasLength(1), reason: 'no new player');
    });

    testWidgets('a word opens a panel over the video, from the left: its line stays in view (QA round 6 iPhone M1)', (tester) async {
      await tester.runAsync(loadFonts);
      final h = await pumpClips(tester, threeClips(), size: sideways);
      final a = h.recorder.of('a');
      a.tick(22);
      await tester.pump();
      final line = tester.getRect(find.byKey(const ValueKey('clip-en')).first);
      await tester.tapOnText(find.textRange.ofSubstring('second'));
      await tester.pumpAndSettle();
      expect(find.byType(WordSheet), findsOneWidget);
      final panel = tester.getRect(find.byKey(const ValueKey('side-panel')));
      expect(panel.left, 0);
      expect(panel.height, sideways.height);
      expect(panel.right, lessThanOrEqualTo(line.left), reason: 'the line with the word is not covered');
      expect(a.playing, isFalse);
    });

    for (final size in const [Size(844, 390), Size(844, 330), Size(740, 300)]) {
      testWidgets('${size.width.toInt()}x${size.height.toInt()}: the lines start right of the word panel (QA round 7 iPhone L3)', (tester) async {
        await tester.runAsync(loadFonts);
        // Large text on a short window (a browser's bars): the lines need the height,
        // the video column is narrower than the panel.
        tester.platformDispatcher.textScaleFactorTestValue = 1.3;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final h = await pumpClips(tester, threeClips(), size: size);
        h.recorder.of('a').tick(22);
        await tester.pump();
        await tester.tapOnText(find.textRange.ofSubstring('second'));
        await tester.pumpAndSettle();
        final panel = tester.getRect(find.byKey(const ValueKey('side-panel')));
        for (final line in tester.widgetList(find.byKey(const ValueKey('clip-en')))) {
          final rect = tester.getRect(find.byWidget(line));
          if (rect.right <= 0 || rect.left >= size.width) continue; // another page
          expect(rect.left, greaterThanOrEqualTo(panel.right), reason: 'the whole line is in view');
        }
        expect(tester.takeException(), isNull);
        // Closed: the lines go back to their place.
        await tester.tapAt(Offset(size.width - 20, size.height / 2));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('side-panel')), findsNothing);
      });
    }

    test('ClipLayout.panelOverlap: how far the panel reaches past the video column', () {
      expect(ClipLayout.panelOverlap(844, 372), closeTo(422 - 372, 0.01));
      expect(ClipLayout.panelOverlap(844, 500), 0);
    });

    testWidgets('a word sheet open while the phone is turned changes form and keeps its state', (tester) async {
      await tester.runAsync(loadFonts);
      final h = await pumpClips(tester, threeClips(), size: const Size(390, 844));
      h.recorder.of('a').tick(22);
      await tester.pump();
      await tester.tapOnText(find.textRange.ofSubstring('second'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('bottom-sheet')), findsOneWidget);
      final sheet = tester.state(find.byType(WordSheet));
      final lookups = h.logged.where((e) => e.$1 == 'word_lookup').length;
      tester.view.physicalSize = sideways * 3;
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('side-panel')), findsOneWidget);
      expect(find.byKey(const ValueKey('bottom-sheet')), findsNothing);
      expect(tester.state(find.byType(WordSheet)), same(sheet));
      tester.view.physicalSize = const Size(390, 844) * 3;
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('bottom-sheet')), findsOneWidget);
      expect(tester.state(find.byType(WordSheet)), same(sheet));
      expect(h.logged.where((e) => e.$1 == 'word_lookup').length, lookups, reason: 'not looked up again');
    });

    testWidgets('the swipe hint sits on the video at the side', (tester) async {
      await pumpClips(tester, threeClips(), hint: true, size: sideways);
      await tester.pump(const Duration(milliseconds: 100));
      final hint = tester.getRect(find.text('Swipe up for next'));
      final video = tester.getRect(find.byType(AspectRatio).first);
      expect(hint.left, greaterThanOrEqualTo(video.left));
      expect(hint.right, lessThanOrEqualTo(video.right));
      expect(hint.bottom, lessThanOrEqualTo(video.bottom));
    });

    testWidgets('Watch full video opens the video where the clip is, from the chip or the area around it', (tester) async {
      final h = await pumpClips(tester, threeClips(), shell: true, size: sideways);
      await tester.pumpAndSettle();
      h.recorder.of('a').tick(14);
      final chip = tester.getRect(find.textContaining('Watch full video'));
      await tester.tapAt(chip.center);
      await tester.pumpAndSettle();
      expect(find.text('route:watch vid00000001 t=14'), findsOneWidget);
      expect(h.logged.map((e) => e.$1), contains('clip_open_video'));
      tester.state<NavigatorState>(find.byType(Navigator).first).pop();
      await tester.pumpAndSettle();
      // Below the chip, inside its touch target.
      final target = tester.getRect(find.bySemanticsLabel(RegExp('^Watch full video')));
      await tester.tapAt(Offset(chip.center.dx, (chip.bottom + target.bottom) / 2 + 1));
      await tester.pumpAndSettle();
      expect(find.textContaining('route:watch vid00000001'), findsOneWidget);
    });

    test('the layout: side by side from 1.6 times as wide as tall', () {
      expect(ClipLayout.isSideBySide(sideways), isTrue);
      expect(ClipLayout.isSideBySide(const Size(820, 1180)), isFalse);
      expect(ClipLayout.isSideBySide(const Size(600, 400)), isFalse);
      expect(ClipLayout.isSideBySide(const Size(400, double.infinity)), isFalse);
      expect(ClipLayout.captionWidth(sideways), sideways.width / 2 - ClipLayout.captionPadding.horizontal);
      expect(ClipLayout.captionWidth(const Size(390, 844)), 390 - ClipLayout.captionPadding.horizontal);
    });
  });

  testWidgets('a tablet sets the lines in the middle of their room (QA round 5 iPad H2)', (tester) async {
    await pumpClips(tester, threeClips(), size: const Size(820, 1180));
    final align = tester.widget<Align>(find.ancestor(of: find.byType(ClipLines).first, matching: find.byType(Align)).first);
    expect(align.alignment, Alignment.centerLeft);
    final video = tester.getRect(find.byType(AspectRatio).first);
    expect(video.width, closeTo(820, 0.5));
  });

  testWidgets('a phone keeps the lines at the top', (tester) async {
    await pumpClips(tester, threeClips());
    final align = tester.widget<Align>(find.ancestor(of: find.byType(ClipLines).first, matching: find.byType(Align)).first);
    expect(align.alignment, Alignment.topLeft);
  });

  group('QA round 8', () {
    /// The current page's widgets (the next page is built too, off screen).
    Rect onScreen(WidgetTester tester, Finder f, Size size) {
      for (final e in f.evaluate()) {
        final r = tester.getRect(find.byWidget(e.widget));
        if (r.top >= 0 && r.top < size.height && r.left >= 0 && r.left < size.width) return r;
      }
      throw StateError('not on screen: $f');
    }

    for (final size in const [Size(1180, 820), Size(1024, 768)]) {
      final name = '${size.width.toInt()}x${size.height.toInt()}';
      testWidgets('$name: the speed sheet is a row of chips below the lines (iPad M2)', (tester) async {
        await tester.runAsync(loadFonts);
        final h = await pumpClips(tester, threeClips(), size: size);
        h.recorder.of('a').tick(22);
        await tester.pump();
        await tester.pump();
        final tr = onScreen(tester, find.byKey(const ValueKey('clip-tr')), size);
        await tester.tap(find.bySemanticsLabel('Playback speed').first);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('speed-chips')), findsOneWidget);
        expect(tester.getRect(find.text('Playback speed').last).top, greaterThanOrEqualTo(tr.bottom), reason: 'the subtitles stay in view');
        await tester.tap(find.text('1.25x'));
        await tester.pumpAndSettle();
        expect(h.recorder.of('a').calls, contains('rate:1.25'));
      });

      testWidgets('$name: the word sheet stays below the lines (iPad L1)', (tester) async {
        await tester.runAsync(loadFonts);
        final h = await pumpClips(tester, threeClips(), size: size);
        h.recorder.of('a').tick(22);
        await tester.pump();
        await tester.pump();
        await tester.tapOnText(find.textRange.ofSubstring('second'));
        await tester.pumpAndSettle();
        expect(find.byType(WordSheet), findsOneWidget);
        final tr = onScreen(tester, find.byKey(const ValueKey('clip-tr')), size);
        final sheet = tester.getRect(find.byKey(const ValueKey('bottom-sheet')));
        expect(sheet.top, greaterThanOrEqualTo(tr.bottom), reason: 'the line with the word is in view');
        expect(size.height - tr.bottom, greaterThanOrEqualTo(SheetRoom.minHeight - 1), reason: 'the video gave up the room');
        // Closed: the video is whole again.
        final shrunk = onScreen(tester, find.byType(AspectRatio), size).height;
        await tester.tapAt(const Offset(20, 20));
        await tester.pumpAndSettle();
        expect(onScreen(tester, find.byType(AspectRatio), size).height, greaterThan(shrunk));
      });
    }

    testWidgets('a phone upright keeps the list of speeds', (tester) async {
      final h = await pumpClips(tester, threeClips(), size: const Size(390, 844));
      h.recorder.of('a').tick(22);
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('Playback speed').first);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('speed-chips')), findsNothing);
      expect(find.text('Normal (1x)'), findsOneWidget);
    });

    int tapLayers() => find.byWidgetPredicate((w) => w is Semantics && w.properties.label == 'Play or pause the clip').evaluate().length;

    testWidgets('an ad: "Ad" in place of the time, nothing of ours over YouTube\'s UI, announced; the clip comes back (iPhone M2)', (tester) async {
      ClipPlayback.web = true;
      addTearDown(() => ClipPlayback.web = kIsWeb);
      final semantics = tester.ensureSemantics();
      final h = await pumpClips(tester, threeClips(), size: const Size(390, 844));
      final a = h.recorder.of('a');
      a.tick(14);
      await tester.pump();
      expect(find.text('Clip · 0:04 / 0:42'), findsOneWidget);
      final layers = tapLayers();
      tester.takeAnnouncements();
      a.startAd();
      await tester.pump();
      expect(a.adShowing, isTrue);
      expect(a.calls, contains('ad true'));
      expect(find.byKey(const ValueKey('clip-ad-label')), findsOneWidget);
      expect(find.text('Clip · 0:04 / 0:42'), findsNothing);
      expect(find.byKey(const ValueKey('clip-centre-button')), findsNothing);
      expect(tapLayers(), layers - 1, reason: 'YouTube takes the taps');
      expect(tester.takeAnnouncements().map((e) => e.message), contains(clipAdNotice));
      // The ad's clock moves nothing.
      a.tick(1);
      await tester.pump();
      expect(a.position.value, 14);
      a.endAd();
      await tester.pump();
      expect(a.adShowing, isFalse);
      expect(a.calls, containsAllInOrder(['ad false', 'seek:10.0']));
      expect(find.byKey(const ValueKey('clip-ad-label')), findsNothing);
      expect(tapLayers(), layers);
      semantics.dispose();
      await tester.pump(const Duration(seconds: 6));
    });

    for (final (size, scale) in const [(Size(375, 553), 1.0), (Size(320, 568), 1.0), (Size(360, 640), 1.3), (Size(320, 658), 1.3)]) {
      testWidgets('${size.width.toInt()}x${size.height.toInt()} at ${(scale * 100).round()}%: the swipe hint and the time chip clear the centre button (iPhone L3, Android L3)', (tester) async {
        ClipPlayback.web = true;
        addTearDown(() => ClipPlayback.web = kIsWeb);
        await tester.runAsync(loadFonts);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final h = await pumpClips(tester, threeClips(), hint: true, size: size);
        h.recorder.of('a').tick(10.5);
        await tester.pump(const Duration(milliseconds: 100));
        final button = onScreen(tester, find.byKey(const ValueKey('clip-centre-button')), size);
        final chip = onScreen(tester, find.textContaining('Clip · '), size);
        expect(chip.bottom, lessThanOrEqualTo(button.top), reason: 'the time chip');
        final hint = find.text('Swipe up for next');
        if (hint.evaluate().isNotEmpty) {
          final r = tester.getRect(hint);
          expect(r.top, greaterThanOrEqualTo(button.bottom), reason: 'the hint is under the button');
          final video = onScreen(tester, find.byType(AspectRatio), size);
          expect(r.bottom, lessThanOrEqualTo(video.bottom));
        }
        expect(tester.takeException(), isNull);
        await tester.pump(const Duration(seconds: 7));
      });
    }

    test('swipeHintPlace: under the button, compact in a short box, none in a tiny one', () {
      ClipPlayback.web = true;
      addTearDown(() => ClipPlayback.web = kIsWeb);
      expect(swipeHintPlace(const Rect.fromLTWH(0, 0, 390, 219))!.compact, isFalse);
      expect(swipeHintPlace(const Rect.fromLTWH(0, 0, 260, 146))!.compact, isTrue);
      expect(swipeHintPlace(const Rect.fromLTWH(0, 0, 160, 90)), isNull);
    });

    testWidgets('side by side: the progress bar runs from the video\'s left edge (Android L2)', (tester) async {
      final h = await pumpClips(tester, threeClips(), size: const Size(640, 360));
      h.recorder.of('a').tick(20);
      await tester.pump();
      final video = onScreen(tester, find.byType(AspectRatio), const Size(640, 360));
      final bar = onScreen(tester, find.byType(ClipProgressBar), const Size(640, 360));
      expect(bar.left, video.left);
      expect(bar.width, closeTo(video.width, 0.5));
    });

    testWidgets('the current English line is read whole (Android)', (tester) async {
      final semantics = tester.ensureSemantics();
      final h = await pumpClips(tester, threeClips());
      h.recorder.of('a').tick(22);
      await tester.pump();
      expect(find.bySemanticsLabel('Trains here leave on time, to the second.'), findsWidgets);
      semantics.dispose();
    });
  });
}
