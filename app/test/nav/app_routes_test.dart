import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/app.dart';
import 'package:solo_tube/auth/local_auth.dart';
import 'package:solo_tube/core/appearance.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/data/static_repository.dart';
import 'package:solo_tube/features/auth/otp_screen.dart';
import 'package:solo_tube/features/auth/sign_in_screen.dart';
import 'package:solo_tube/features/channel_vote/channel_vote_screen.dart';
import 'package:solo_tube/features/channels/channel_screen.dart';
import 'package:solo_tube/features/channels/following_screen.dart';
import 'package:solo_tube/features/clips/clips_feed_screen.dart';
import 'package:solo_tube/features/dictation/dictation_screen.dart';
import 'package:solo_tube/features/flashcards/flashcard_screen.dart';
import 'package:solo_tube/features/growth/invite_screen.dart';
import 'package:solo_tube/features/growth/link_screens.dart';
import 'package:solo_tube/features/home/home_screen.dart';
import 'package:solo_tube/features/notifications/notif_permission_screen.dart';
import 'package:solo_tube/features/notifications/notifications_screen.dart';
import 'package:solo_tube/features/onboarding/language_screen.dart';
import 'package:solo_tube/features/onboarding/level_screen.dart';
import 'package:solo_tube/features/onboarding/topics_screen.dart';
import 'package:solo_tube/features/onboarding/welcome_screen.dart';
import 'package:solo_tube/features/player/player_screen.dart';
import 'package:solo_tube/features/premium/devices_screen.dart';
import 'package:solo_tube/features/premium/premium_screen.dart';
import 'package:solo_tube/features/premium/stats_screen.dart';
import 'package:solo_tube/features/profile/profile_screen.dart';
import 'package:solo_tube/features/profile/settings_screen.dart';
import 'package:solo_tube/features/profile/video_list_screens.dart';
import 'package:solo_tube/features/search/search_screen.dart';
import 'package:solo_tube/features/seasonal/seasonal_playlist_screen.dart';
import 'package:solo_tube/features/streak/streak_screen.dart';
import 'package:solo_tube/features/translate/pronouncer.dart';
import 'package:solo_tube/features/words/words_screen.dart';
import 'package:solo_tube/theme/colors.dart';

import '../support/fake_webview.dart';
import '../support/harness.dart' show FakePronouncer, loadFonts;

/// A snapshot with one video: enough for every page to render its content.
class _Snapshot implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    final path = o.uri.path;
    Object? data;
    if (path.endsWith('/catalog.json')) {
      data = {
        'videos': [
          {
            'id': 'vid00000001',
            'title': 'A walk in Hanoi',
            'duration_sec': 300,
            'level': 5,
            'topic_ids': [1],
            'published_at': '2026-12-01T00:00:00Z',
            'channel': {'id': 'UCaaaaaaaaaaaaaaaaaaaaaa', 'title': 'City Diaries'},
          },
        ],
      };
    }
    if (path.endsWith('/clips.json')) data = {'clips': <Object>[]};
    if (data == null) return ResponseBody.fromString('not found', 404);
    return ResponseBody.fromString(jsonEncode(data), 200);
  }

  @override
  void close({bool force = false}) {}
}

class _App {
  _App(this.container, this.local);
  final ProviderContainer container;
  final LocalStore local;
  GoRouter get router => container.read(routerProvider);
  String get location => router.routerDelegate.currentConfiguration.uri.toString();
}

Future<_App> _pumpApp(
  WidgetTester tester, {
  bool onboarded = true,
  bool languageChosen = true,
  ThemeMode? theme,
  Brightness platform = Brightness.dark,
}) async {
  await tester.runAsync(loadFonts);
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  tester.platformDispatcher.platformBrightnessTestValue = platform;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
  FakeWebViewPlatform.install();
  SharedPreferences.setMockInitialValues({
    'onboarded': onboarded,
    'level': 5.0,
    'topics': ['1', '2', '3'],
    'guest_id': 'anon-1',
    if (languageChosen) 'native_lang': 'vi',
    if (languageChosen) 'native_lang_chosen': true,
  });
  final local = LocalStore(await SharedPreferences.getInstance());
  final container = ProviderContainer(
    overrides: [
      localStoreProvider.overrideWithValue(local),
      authServiceProvider.overrideWithValue(LocalAuthService(local)),
      repositoryProvider.overrideWithValue(StaticRepository(local, dio: Dio()..httpClientAdapter = _Snapshot(), base: 'http://snap')),
      pronouncerProvider.overrideWithValue(FakePronouncer()),
    ],
  );
  addTearDown(container.dispose);
  if (theme != null) await container.read(themeModeProvider.notifier).set(theme);
  await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const SoloTubeApp()));
  await _settle(tester);
  return _App(container, local);
}

/// Lets loads finish without waiting for endless spinners.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await tester.pump(const Duration(milliseconds: 300));
  }
}

void main() {
  // Thumbnails go through the image cache, which lives in the temp directory.
  setUpAll(() {
    final dir = Directory.systemTemp.createTempSync('app_routes_test');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
  });

  testWidgets('a first run starts on the native language picker, whatever link is opened', (tester) async {
    final app = await _pumpApp(tester, onboarded: false, languageChosen: false);
    expect(find.byType(LanguageScreen), findsOneWidget);
    expect(app.location, '/onboarding/language');
    for (final path in ['/words', '/welcome', '/onboarding/level', '/onboarding/topics']) {
      app.router.go(path);
      await _settle(tester);
      expect(find.byType(LanguageScreen), findsOneWidget, reason: path);
    }
    app.router.go('/signin');
    await _settle(tester);
    expect(find.byType(SignInScreen), findsOneWidget, reason: 'a sign-in link stays open');
  });

  testWidgets('first run, end to end: language, then Welcome and the steps in that language, then the link opened first', (tester) async {
    final app = await _pumpApp(tester, onboarded: false, languageChosen: false);
    app.router.go('/words');
    await _settle(tester);
    await tester.tap(find.text('Tiếng Việt'));
    await _settle(tester);
    await tester.tap(find.text('Tiếp tục'));
    await _settle(tester);
    expect(find.byType(WelcomeScreen), findsOneWidget);
    expect(find.text('Học tiếng Anh qua những video bạn thật sự thích'), findsOneWidget);
    await tester.tap(find.text('Bắt đầu'));
    await _settle(tester);
    expect(find.byType(LevelScreen), findsOneWidget);
    expect(find.text('Bước 1/2'), findsOneWidget);
    await tester.tap(find.text('Tiếp tục'));
    await _settle(tester);
    expect(find.byType(TopicsScreen), findsOneWidget);
    expect(find.text('Bước 2/2'), findsOneWidget);
    // The answers kept from an earlier run (1, 2, 3): one more, and one less.
    await tester.tap(find.text('Du\u00A0lịch'));
    await tester.tap(find.text('Khoa\u00A0học dễ\u00A0hiểu'));
    await _settle(tester);
    await tester.tap(find.text('Tiếp tục'));
    await _settle(tester);
    expect(app.location, '/words', reason: 'the link opened before onboarding');
    expect(app.local.onboarded, isTrue);
    expect(app.local.topics, [1, 2, 5]);
    expect(app.local.nativeLang, 'vi');
  });

  testWidgets('relaunched after picking a language: Welcome first, and its chip goes back to the picker', (tester) async {
    final app = await _pumpApp(tester, onboarded: false);
    expect(find.byType(WelcomeScreen), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('welcome-language')));
    await _settle(tester);
    expect(find.byType(LanguageScreen), findsOneWidget);
    await tester.tap(find.text('Tiếp tục'));
    await _settle(tester);
    expect(find.byType(WelcomeScreen), findsOneWidget);
    expect(app.location, '/welcome');
  });

  testWidgets('a new learner who has picked a language starts on Welcome, whatever link they open', (tester) async {
    final app = await _pumpApp(tester, onboarded: false);
    expect(find.byType(WelcomeScreen), findsOneWidget);
    app.router.go('/words');
    await _settle(tester);
    expect(find.byType(WelcomeScreen), findsOneWidget);
    // Onboarding screens themselves are open.
    for (final (path, type) in [('/onboarding/language', LanguageScreen), ('/onboarding/level', LevelScreen), ('/onboarding/topics', TopicsScreen)]) {
      app.router.go(path);
      await _settle(tester);
      expect(find.byType(type), findsOneWidget, reason: path);
    }
  });

  testWidgets('every route opens its page', (tester) async {
    final app = await _pumpApp(tester);
    expect(app.location, '/home');
    expect(find.byType(HomeScreen), findsOneWidget);

    final routes = <String, Type>{
      '/signin': SignInScreen,
      '/signin/code': OtpScreen,
      '/settings/topics': TopicsScreen,
      '/dictation?video=vid00000001': DictationScreen,
      '/flashcards': FlashcardScreen,
      '/streak': StreakScreen,
      '/search?q=hanoi': SearchScreen,
      '/notifications': NotificationsScreen,
      '/notifications/permission?channel=City%20Diaries': NotifPermissionScreen,
      '/following': FollowingScreen,
      '/premium?feature=translate': PremiumScreen,
      '/settings/devices': DevicesScreen,
      '/devices/limit': DeviceLimitScreen,
      '/stats': StatsScreen,
      '/settings': SettingsScreen,
      '/saved': SavedVideosScreen,
      '/history': WatchHistoryScreen,
      '/channel-vote': ChannelVoteScreen,
      '/season/tet': SeasonalPlaylistScreen,
      '/channel/UCaaaaaaaaaaaaaaaaaaaaaa': ChannelScreen,
      '/invite?code=ABCD2345': InviteScreen,
      '/s/abc': ShortLinkScreen,
      '/clip/abc': ClipLinkScreen,
      '/clips': ClipsFeedScreen,
      '/words': WordsScreen,
      '/profile': ProfileScreen,
      '/watch/vid00000001?t=12': PlayerScreen,
    };
    for (final e in routes.entries) {
      app.router.go(e.key);
      await _settle(tester);
      expect(find.byType(e.value), findsOneWidget, reason: e.key);
    }
    // The player keeps timers (YouTube's API waits up to 30 s): leave it first.
    app.router.go('/home');
    await _settle(tester);
    await tester.pump(const Duration(seconds: 31));
  });

  testWidgets('the root, an unknown link and onboarding pages lead Home once onboarded', (tester) async {
    final app = await _pumpApp(tester);
    for (final path in ['/', '/no/such/page', '/welcome', '/onboarding/language', '/onboarding/level']) {
      app.router.go(path);
      await _settle(tester);
      expect(app.location, '/home', reason: path);
    }
  });

  testWidgets('an invite short link opens the invite page with its code', (tester) async {
    final app = await _pumpApp(tester);
    app.router.go('/i/abcd-2345');
    await _settle(tester);
    expect(find.byType(InviteScreen), findsOneWidget);
    expect(app.location, startsWith('/invite'));
  });

  testWidgets('finishing onboarding refreshes the router (the gate opens)', (tester) async {
    final app = await _pumpApp(tester, onboarded: false);
    app.router.go('/profile');
    await _settle(tester);
    expect(find.byType(WelcomeScreen), findsOneWidget);
    await app.container.read(profileProvider.notifier).completeOnboarding();
    await _settle(tester);
    expect(app.location, '/home', reason: 'Welcome is left by itself');
  });

  group('theme', () {
    Color frameColor(WidgetTester tester) => tester.widget<MaterialApp>(find.byType(MaterialApp)).color!;
    SystemUiOverlayStyle overlay(WidgetTester tester) =>
        tester.widgetList<AnnotatedRegion<SystemUiOverlayStyle>>(find.byType(AnnotatedRegion<SystemUiOverlayStyle>)).first.value;

    testWidgets('dark: dark browser colour and light status bar icons', (tester) async {
      await _pumpApp(tester, theme: ThemeMode.dark);
      expect(frameColor(tester), StColors.bg);
      expect(overlay(tester).statusBarIconBrightness, Brightness.light);
      expect(overlay(tester).systemNavigationBarIconBrightness, Brightness.light);
    });

    testWidgets('light: light browser colour and dark icons', (tester) async {
      await _pumpApp(tester, theme: ThemeMode.light);
      expect(frameColor(tester), StColors.lBg);
      expect(overlay(tester).statusBarIconBrightness, Brightness.dark);
      expect(overlay(tester).statusBarBrightness, Brightness.light);
    });

    testWidgets('system: follows the platform', (tester) async {
      await _pumpApp(tester, theme: ThemeMode.system, platform: Brightness.light);
      expect(frameColor(tester), StColors.lBg);
    });
  });
}
