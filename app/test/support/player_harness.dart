import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/features/player/cropped_player.dart';
import 'package:solo_tube/core/app_frame.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/features/player/player_screen.dart';
import 'package:solo_tube/features/player/player_session.dart';
import 'package:solo_tube/features/translate/pronouncer.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/theme/app_theme.dart';

import 'fake_webview.dart';
import 'fakes.dart';
import 'harness.dart' show FakePronouncer, loadFonts;

const playerVideoId = 'vid00000001';

const playerCues = [
  Cue(index: 0, start: 0, end: 4, en: 'People built the first cities', tr: 'Con người xây những thành phố đầu tiên'),
  Cue(index: 1, start: 4, end: 8, en: 'with monumental architecture', tr: 'với các công trình kiến trúc đồ sộ'),
];

/// The repository the player reads: one video with two subtitle lines.
class PlayerRepo extends FakeRepo {
  PlayerRepo() : super(syncs: false);

  final follows = <String>[];

  @override
  Future<VideoDetail> video(String id) async => VideoDetail(
    card: VideoCard(
      id: id,
      title: 'The rise and fall of the first empire',
      thumbnailUrl: '',
      durationSec: 300,
      publishedAt: null,
      level: 5,
      topicIds: const [1],
      channel: const ChannelRef(id: 'ch1', title: 'TED-Ed', thumbnailUrl: ''),
    ),
    description: '',
    following: false,
  );

  @override
  Future<List<Cue>> subtitles(String id, String lang) async => playerCues;

  @override
  Future<List<VideoCard>> related(String id) async => const [];

  @override
  Future<void> saveProgress(String id, double positionSec, int durationSec, {double watchedDelta = 0}) async {}

  @override
  Future<DictEntry> lookup(String word, String lang, {bool audioOnly = false}) async =>
      DictEntry(lemma: word, ipaUs: '/$word/', ipaUk: '', pos: 'adjective', meaning: 'nghĩa', definition: '', tip: '');
}

/// The browser side of the web fullscreen, driven by the test.
class FakeWebFullscreen extends WebFullscreen {
  FakeWebFullscreen({this.supported = false});

  /// Whether the browser has a real fullscreen (Android Chrome: yes; iPhone: no).
  @override
  final bool supported;

  int requests = 0, exits = 0;
  void Function()? _onExit;
  int listeners = 0;

  /// The browser leaves fullscreen by itself (Android Chrome's Back, Esc).
  void browserExits() => _onExit?.call();

  @override
  void request() => requests++;
  @override
  void exit() => exits++;
  @override
  void Function() listenForExit(void Function() onExit) {
    _onExit = onExit;
    listeners++;
    return () {
      listeners--;
      _onExit = null;
    };
  }
}

class PlayerHarness {
  PlayerHarness(this.tester, this.web, this.platform, this.router);
  final WidgetTester tester;
  final FakeWebFullscreen? web;
  final FakeWebViewPlatform platform;
  final GoRouter router;

  FakeWebViewController get page => platform.controllers.first;
  String get playerId => 'youtube_$playerVideoId';

  /// The player page reports a state ("StateChange": 1 playing, 2 paused).
  Future<void> state(int code) async {
    page.send(playerId, {'StateChange': code});
    await tester.pump(); // the controller's stream delivers it
    await tester.pump(); // the screen rebuilds
  }

  /// The player page reports the playback position (the subtitle line follows).
  Future<void> at(double seconds) async {
    page.send(playerId, {'VideoState': '{"currentTime": $seconds, "loadedFraction": 0.5}'});
    await tester.pump(); // the controller's stream delivers it
    await tester.pump(); // the screen rebuilds
  }
}

/// The player page the app loads (see CroppedYoutubePlayerController).
const _playerPage = playerPageAsset;

/// Pumps the player for [playerVideoId] in the app's frame: a [view] sized window
/// on a screen whose shortest side is [screen] (a phone by default).
Future<PlayerHarness> pumpPlayer(
  WidgetTester tester, {
  Size view = const Size(390, 844),
  double screen = 390,
  FakeWebFullscreen? web,
  List<Override> overrides = const [],
  bool ready = true,
  bool cued = true,
  PlayerRepo? repo,
}) async {
  await tester.runAsync(loadFonts);
  tester.view.physicalSize = view;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final platform = FakeWebViewPlatform.install();
  // The player page is read from the assets afresh: a copy cached by an earlier
  // test belongs to that test's (finished) zone and would never be delivered.
  rootBundle.evict(_playerPage);
  SharedPreferences.setMockInitialValues({});
  final local = LocalStore(await SharedPreferences.getInstance());
  final router = GoRouter(
    initialLocation: '/watch/$playerVideoId',
    observers: [FrameModalObserver()],
    routes: [
      GoRoute(
        path: '/home',
        builder: (_, _) => const Scaffold(body: Center(child: Text('route:home'))),
      ),
      // A page that can open over the player (the notification prompt after a
      // first Follow).
      GoRoute(
        path: '/notifications/permission',
        builder: (_, _) => const Scaffold(body: Center(child: Text('route:notifications'))),
      ),
      GoRoute(
        path: '/watch/:id',
        builder: (_, s) => PlayerScreen(key: ValueKey(s.pathParameters['id']), videoId: s.pathParameters['id']!),
      ),
      GoRoute(
        path: '/channel/:id',
        builder: (_, s) => Scaffold(body: Center(child: Text('route:channel ${s.pathParameters['id']}'))),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        localStoreProvider.overrideWithValue(local),
        repositoryProvider.overrideWithValue(repo ?? PlayerRepo()),
        pronouncerProvider.overrideWithValue(FakePronouncer()),
        webFullscreenProvider.overrideWithValue(web),
        ...overrides,
      ],
      child: MaterialApp.router(
        theme: buildTheme(Brightness.dark),
        routerConfig: router,
        builder: (context, child) => AppFrame(dark: true, screenShortestSide: screen, child: child!),
      ),
    ),
  );
  await tester.pump();
  final h = PlayerHarness(tester, web, platform, router);
  // [ready] false: YouTube's iframe API never answers (a blocked or slow network);
  // the player page itself loads.
  if (!ready) {
    for (var i = 0; i < 50 && !h.page.loaded; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    expect(h.page.loaded, isTrue, reason: 'the player page loads');
    return h;
  }
  // The iframe API is up (calls into the player run at once from here on).
  h.page.send(h.playerId, {'Ready': true});
  // The player page (an asset) loads for real; the session then cues the video.
  for (var i = 0; i < 50 && !h.page.scripts.any((s) => s.contains('cueVideoById')); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump();
  }
  expect(h.page.scripts.any((s) => s.contains('cueVideoById')), isTrue, reason: 'the player is ready');
  // [cued] false: YouTube is still loading the video, its loading cover is up.
  if (!cued) return h;
  // The video is cued: YouTube's loading cover is gone.
  h.page.send(h.playerId, {'StateChange': 5});
  await tester.pump(const Duration(milliseconds: 100));
  return h;
}

/// Taps [target] over the video: the video's gesture layer also listens for a
/// double tap, so a single tap lands once that window has passed.
Future<void> tapOverVideo(WidgetTester tester, Object target) async {
  if (target is Offset) {
    await tester.tapAt(target);
  } else {
    await tester.tap(target as Finder);
  }
  await tester.pump(kDoubleTapTimeout);
  await tester.pumpAndSettle();
}

/// Leaves the player and lets its timers end, at the end of a test.
Future<void> closePlayer(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 12));
}
