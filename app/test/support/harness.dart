import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/core/appearance.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/core/streak.dart';
import 'package:solo_tube/core/words.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/features/flashcards/flashcard_screen.dart';
import 'package:solo_tube/features/premium/devices_screen.dart';
import 'package:solo_tube/features/premium/premium_screen.dart';
import 'package:solo_tube/features/premium/stats_screen.dart';
import 'package:solo_tube/features/growth/invite_screen.dart';
import 'package:solo_tube/features/profile/profile_screen.dart';
import 'package:solo_tube/features/profile/settings_screen.dart';
import 'package:solo_tube/features/profile/video_list_screens.dart';
import 'package:solo_tube/features/shell/main_shell.dart';
import 'package:solo_tube/features/streak/streak_screen.dart';
import 'package:solo_tube/features/translate/pronouncer.dart';
import 'package:solo_tube/features/words/words_screen.dart';
import 'package:solo_tube/models/fsrs.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/theme/app_theme.dart';

import 'fakes.dart';
import 'fake_audio.dart';

class FakePronouncer extends Pronouncer {
  FakePronouncer() : super(clips: FakeClips(), speech: FakeSpeech());
  final spoken = <String>[];
  @override
  Future<void> speak(String word, Voice v) async => spoken.add(word);
  @override
  Future<void> stop() async {}
}

/// A minute clock that never ticks (no timer left behind by a widget test).
class FixedClock extends MinuteClock {
  FixedClock(this.at);
  final DateTime at;
  @override
  DateTime build() => at;
}

class Harness {
  Harness(this.container, this.repo, this.pronouncer, this.local);
  final ProviderContainer container;
  final FakeRepo repo;
  final FakePronouncer pronouncer;
  final LocalStore local;
  List<SavedWord> get words => container.read(savedWordsProvider);
}

bool _fontsLoaded = false;

/// Loads Inter so text is measured as in the app (the test font is much wider).
Future<void> loadFonts() async {
  if (_fontsLoaded) return;
  _fontsLoaded = true;
  final loader = FontLoader('Inter');
  for (final f in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
    loader.addFont(rootBundle.load('assets/fonts/Inter-$f.ttf'));
  }
  await loader.load();
}

/// Pumps the Words tab, flashcards, streak and a placeholder for every other route,
/// inside the real bottom navigation shell, on a phone-sized screen.
Future<Harness> pumpApp(
  WidgetTester tester, {
  String location = '/words',
  List<SavedWord> words = const [],
  Map<String, Object> prefs = const {},
  DateTime? now,
  bool light = false,
  bool syncs = false,
  bool followAppearance = false, // themeMode from Settings > Appearance instead of [light]
  FakeRepo? repo,
  FakeAuth? auth,
  List<Override> overrides = const [],
  Duration? Function(int, Object)? retry,
}) async {
  await tester.runAsync(loadFonts);
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues(prefs);
  final local = LocalStore(await SharedPreferences.getInstance());
  if (words.isNotEmpty) {
    await local.setSavedWords(words);
    await local.setWordsSync({'outbox': <Object>[], 'cursor': '0'}); // not a wave-1 upgrade
  }
  repo ??= FakeRepo(syncs: syncs);
  final pron = FakePronouncer();
  final clock = now ?? DateTime.now();
  final container = ProviderContainer(
    retry: retry,
    overrides: [
      localStoreProvider.overrideWithValue(local),
      authServiceProvider.overrideWithValue(auth ?? FakeAuth()),
      repositoryProvider.overrideWithValue(repo),
      pronouncerProvider.overrideWithValue(pron),
      fsrsSchedulerProvider.overrideWithValue(FsrsScheduler(enableFuzzing: false)),
      clockProvider.overrideWithValue(() => clock),
      minuteClockProvider.overrideWith(() => FixedClock(clock)),
      ...overrides,
    ],
  );
  addTearDown(container.dispose);
  Widget placeholder(String name) => Scaffold(body: Center(child: Text('route:$name')));
  final router = GoRouter(
    initialLocation: location,
    routes: [
      GoRoute(path: '/flashcards', builder: (_, _) => const FlashcardScreen()),
      GoRoute(path: '/streak', builder: (_, _) => const StreakScreen()),
      GoRoute(path: '/dictation', builder: (_, _) => placeholder('dictation')),
      GoRoute(path: '/watch/:id', builder: (_, s) => placeholder('watch ${s.pathParameters['id']} t=${s.uri.queryParameters['t']}')),
      // Profile pages (wave 2).
      GoRoute(path: '/settings', builder: (_, _) => const SettingsScreen()),
      GoRoute(path: '/settings/topics', builder: (_, _) => placeholder('topics')),
      GoRoute(path: '/saved', builder: (_, _) => const SavedVideosScreen()),
      GoRoute(path: '/history', builder: (_, _) => const WatchHistoryScreen()),
      GoRoute(path: '/following', builder: (_, _) => placeholder('following')),
      // Premium (wave 3).
      GoRoute(
        path: '/premium',
        builder: (_, s) => PremiumScreen(feature: s.uri.queryParameters['feature'] ?? '', resumeBuy: s.uri.queryParameters['buy']),
      ),
      GoRoute(path: '/stats', builder: (_, _) => const StatsScreen()),
      GoRoute(path: '/settings/devices', builder: (_, _) => const DevicesScreen()),
      GoRoute(path: '/devices/limit', builder: (_, _) => const DeviceLimitScreen()),
      GoRoute(path: '/signin', builder: (_, _) => placeholder('signin')),
      GoRoute(path: '/welcome', builder: (_, _) => placeholder('welcome')),
      GoRoute(path: '/channel/:id', builder: (_, s) => placeholder('channel ${s.pathParameters['id']}')),
      GoRoute(path: '/invite', builder: (_, s) => InviteScreen(code: s.uri.queryParameters['code'])), // wave 3
      StatefulShellRoute.indexedStack(
        builder: (_, _, shell) => MainShell(shell: shell),
        branches: [
          StatefulShellBranch(
            routes: [GoRoute(path: '/home', builder: (_, _) => placeholder('home'))],
          ),
          StatefulShellBranch(
            routes: [GoRoute(path: '/clips', builder: (_, _) => placeholder('clips'))],
          ),
          StatefulShellBranch(
            routes: [GoRoute(path: '/words', builder: (_, _) => const WordsScreen())],
          ),
          StatefulShellBranch(
            routes: [GoRoute(path: '/profile', builder: (_, _) => const ProfileScreen())],
          ),
        ],
      ),
    ],
  );
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: Consumer(
        builder: (_, ref, _) => MaterialApp.router(
          theme: buildTheme(Brightness.light),
          darkTheme: buildTheme(Brightness.dark),
          themeMode: followAppearance ? ref.watch(themeModeProvider) : (light ? ThemeMode.light : ThemeMode.dark),
          routerConfig: router,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return Harness(container, repo, pron, local);
}
