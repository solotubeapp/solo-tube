import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'core/appearance.dart';
import 'core/orientation.dart';
import 'core/onboarding_gate.dart';
import 'core/platform/browser_bar.dart';
import 'core/platform/route_back_trap.dart';
import 'core/providers.dart';
import 'features/auth/otp_screen.dart';
// Search, channels & new-video notifications (wave 2)
import 'features/channels/channel_screen.dart';
import 'features/channels/following_screen.dart';
import 'features/notifications/notif_permission_screen.dart';
import 'features/notifications/notifications_screen.dart';
import 'features/search/search_screen.dart';
import 'features/auth/sign_in_screen.dart';
import 'features/channel_vote/channel_vote_screen.dart'; // wave 3
import 'features/seasonal/seasonal_playlist_screen.dart'; // wave 3
import 'features/clips/clips_feed_screen.dart';
import 'features/dictation/dictation_screen.dart';
import 'features/flashcards/flashcard_screen.dart';
import 'features/growth/invite_screen.dart';
import 'features/growth/link_screens.dart';
import 'features/home/home_screen.dart';
import 'features/onboarding/language_screen.dart';
import 'features/onboarding/level_screen.dart';
import 'features/onboarding/topics_screen.dart';
import 'features/onboarding/welcome_screen.dart';
import 'features/player/player_screen.dart';
// Premium, devices, detailed stats (wave 3)
import 'features/premium/devices_screen.dart';
import 'features/premium/premium_screen.dart';
import 'features/premium/stats_screen.dart';
import 'features/profile/profile_screen.dart';
import 'features/profile/settings_screen.dart';
import 'features/profile/video_list_screens.dart';
import 'features/shell/main_shell.dart';
import 'features/streak/streak_screen.dart';
import 'features/words/words_screen.dart';
import 'theme/app_theme.dart';
import 'theme/colors.dart';
import 'widgets/snack_bars.dart';

final routerProvider = Provider<GoRouter>((ref) {
  final onboarded = ValueNotifier<bool>(ref.read(profileProvider).onboarded);
  ref.listen(profileProvider.select((p) => p.onboarded), (_, v) => onboarded.value = v);
  ref.onDispose(onboarded.dispose);
  final gate = ref.read(onboardingGateProvider);

  final router = GoRouter(
    initialLocation: '/home',
    // Web: Back closes an open sheet, dialog or overlay first (QA round 4 #3).
    observers: [PagelessRouteBackTrap()],
    refreshListenable: onboarded,
    // An unknown link (old share link, typo) lands on Home instead of an error page.
    onException: (_, _, router) => router.go('/home'),
    redirect: (context, state) {
      rememberInviteFromLink(ref, state.uri); // invite links (wave 3)
      return gate.redirect(location: state.matchedLocation, uri: state.uri.toString(), onboarded: onboarded.value);
    },
    routes: [
      // The site root (path URLs on the web) is Home.
      GoRoute(path: '/', redirect: (_, _) => '/home'),
      GoRoute(path: '/welcome', builder: (_, _) => const WelcomeScreen()),
      GoRoute(path: '/onboarding/language', builder: (_, _) => const LanguageScreen()),
      GoRoute(path: '/onboarding/level', builder: (_, _) => const LevelScreen()),
      GoRoute(path: '/onboarding/topics', builder: (_, _) => const TopicsScreen()),
      GoRoute(path: '/signin', builder: (_, _) => const SignInScreen()),
      GoRoute(
        path: '/signin/code',
        builder: (_, s) => OtpScreen(email: s.extra as String? ?? ''),
      ),
      GoRoute(path: '/settings/topics', builder: (_, _) => const TopicsScreen(editing: true)),
      // Dictation (wave 2): all sentences, or ?video=<id> for one video's.
      GoRoute(
        path: '/dictation',
        builder: (_, s) => DictationScreen(videoId: s.uri.queryParameters['video']),
      ),
      GoRoute(
        path: '/watch/:id',
        builder: (_, s) => PlayerScreen(
          key: ValueKey(s.pathParameters['id']),
          videoId: s.pathParameters['id']!,
          startAt: double.tryParse(s.uri.queryParameters['t'] ?? '') ?? 0,
        ),
      ),
      // Wave 2: flashcards + streak.
      GoRoute(path: '/flashcards', builder: (_, _) => const FlashcardScreen()),
      GoRoute(path: '/streak', builder: (_, _) => const StreakScreen()),
      // Search, channels & new-video notifications (wave 2)
      GoRoute(
        path: '/search',
        builder: (_, s) => SearchScreen(initialQuery: s.uri.queryParameters['q'] ?? ''),
      ),
      GoRoute(path: '/notifications', builder: (_, _) => const NotificationsScreen()),
      GoRoute(
        path: '/notifications/permission',
        builder: (_, s) => NotifPermissionScreen(channelTitle: s.uri.queryParameters['channel']),
      ),
      GoRoute(path: '/following', builder: (_, _) => const FollowingScreen()),
      // Premium, devices, detailed stats (wave 3). ?feature= says which limit opened it;
      // ?buy= continues a purchase that waited for sign-in (review #30).
      GoRoute(
        path: '/premium',
        pageBuilder: (_, s) => MaterialPage(
          key: s.pageKey,
          fullscreenDialog: true,
          child: PremiumScreen(feature: s.uri.queryParameters['feature'] ?? '', resumeBuy: s.uri.queryParameters['buy']),
        ),
      ),
      GoRoute(path: '/settings/devices', builder: (_, _) => const DevicesScreen()),
      GoRoute(
        path: '/devices/limit',
        pageBuilder: (_, s) => MaterialPage(key: s.pageKey, fullscreenDialog: true, child: const DeviceLimitScreen()),
      ),
      GoRoute(path: '/stats', builder: (_, _) => const StatsScreen()),
      // Profile pages (wave 2, QA #10): settings behind the gear, saved videos, history.
      GoRoute(path: '/settings', builder: (_, _) => const SettingsScreen()),
      GoRoute(path: '/saved', builder: (_, _) => const SavedVideosScreen()),
      GoRoute(path: '/history', builder: (_, _) => const WatchHistoryScreen()),
      // Wave 3: Profile > Channel vote; a seasonal pack's playlist.
      GoRoute(path: '/channel-vote', builder: (_, _) => const ChannelVoteScreen()),
      GoRoute(
        path: '/season/:id',
        builder: (_, s) => SeasonalPlaylistScreen(key: ValueKey(s.pathParameters['id']), packId: s.pathParameters['id']!),
      ),
      GoRoute(
        path: '/channel/:id',
        builder: (_, s) => ChannelScreen(key: ValueKey(s.pathParameters['id']), channelId: s.pathParameters['id']!),
      ),
      // Invites, share links, shared clips (wave 3).
      GoRoute(path: '/invite', builder: (_, s) => InviteScreen(code: s.uri.queryParameters['code'])),
      GoRoute(path: '/i/:code', redirect: (_, s) => inviteLinkRedirect(s.pathParameters['code']!)),
      GoRoute(
        path: '/s/:id',
        builder: (_, s) => ShortLinkScreen(key: ValueKey(s.pathParameters['id']), id: s.pathParameters['id']!),
      ),
      GoRoute(
        path: '/clip/:id',
        builder: (_, s) => ClipLinkScreen(key: ValueKey(s.pathParameters['id']), id: s.pathParameters['id']!),
      ),
      StatefulShellRoute.indexedStack(
        builder: (_, _, shell) => TabBackToHome(shell: shell, child: MainShell(shell: shell)),
        branches: [
          StatefulShellBranch(
            observers: [PagelessRouteBackTrap()],
            routes: [GoRoute(path: '/home', builder: (_, _) => const HomeScreen())],
          ),
          StatefulShellBranch(
            observers: [PagelessRouteBackTrap()],
            routes: [GoRoute(path: '/clips', builder: (_, s) => ClipsFeedScreen(linkedClip: s.uri.queryParameters['c']))], // Clips (wave 2)
          ),
          StatefulShellBranch(
            observers: [PagelessRouteBackTrap()],
            routes: [GoRoute(path: '/words', builder: (_, _) => const WordsScreen())],
          ),
          StatefulShellBranch(
            observers: [PagelessRouteBackTrap()],
            routes: [GoRoute(path: '/profile', builder: (_, _) => const ProfileScreen())],
          ),
        ],
      ),
    ],
  );
  // "Removed “x” · Undo" and "Saved for later · View" close on another page.
  final snackBars = SnackBarsPerPage(changes: router.routerDelegate, path: () => router.routerDelegate.currentConfiguration.uri.path);
  ref.onDispose(snackBars.dispose);
  return router;
});

class SoloTubeApp extends ConsumerWidget {
  const SoloTubeApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Web: Chrome's address bar (the theme-color meta, which the engine sets from this
    // colour) follows the app's light or dark background.
    final mode = ref.watch(themeModeProvider);
    final darkUi = mode == ThemeMode.dark || (mode == ThemeMode.system && MediaQuery.platformBrightnessOf(context) == Brightness.dark);
    return MaterialApp.router(
      title: 'Solo Tube',
      color: darkUi ? StColors.bg : StColors.lBg,
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      themeMode: ref.watch(themeModeProvider),
      routerConfig: ref.watch(routerProvider),
      builder: (context, child) {
        final dark = Theme.of(context).brightness == Brightness.dark;
        // Status bar icons follow the theme; the player and Clips set their own (light).
        // Edge to edge (AppOrientation.lockPortrait): the navigation bar is transparent
        // too, and its buttons (3-button mode) follow the theme so they stay visible.
        // Web: the browser's address bar takes the page colour (withBrowserBar).
        child = AnnotatedRegion<SystemUiOverlayStyle>(
          value: withBrowserBar(
            SystemUiOverlayStyle(
              statusBarColor: Colors.transparent,
              statusBarIconBrightness: dark ? Brightness.light : Brightness.dark, // Android
              statusBarBrightness: dark ? Brightness.dark : Brightness.light, // iOS
              systemNavigationBarColor: Colors.transparent,
              systemNavigationBarDividerColor: Colors.transparent,
              systemNavigationBarIconBrightness: dark ? Brightness.light : Brightness.dark,
              systemNavigationBarContrastEnforced: false,
            ),
            dark ? StColors.bg : StColors.lBg,
          ),
          child: child!,
        );
        if (!kIsWeb) return NativeWidthCap(dark: dark, child: child);
        // On a wide browser window, show the app at phone width. A phone held
        // sideways (short height) uses the full width so the landscape player fills
        // the screen. Same widget tree either way, so rotating never rebuilds the
        // page (or reloads the video).
        final phoneLandscape = MediaQuery.sizeOf(context).height < 560;
        return ColoredBox(
          color: dark ? Colors.black : const Color(0xFFE8E8E8),
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: phoneLandscape ? double.infinity : 480),
              child: child,
            ),
          ),
        );
      },
    );
  }
}

/// Tablets and unfolded foldables (Android 16+ ignores the portrait lock at 600 dp and
/// wider, so the app can also run in landscape there): every screen is designed for a
/// phone, so the app is shown as a centered column of at most [maxWidth], like the
/// web app on a wide window. The player's fullscreen uses the whole window. Phones are
/// never affected (narrower than [maxWidth]). Same widget tree either way, so a fold
/// or rotation never rebuilds the pages (or reloads a video).
class NativeWidthCap extends StatelessWidget {
  const NativeWidthCap({super.key, required this.dark, required this.child});
  final bool dark;
  final Widget child;

  static const maxWidth = 600.0;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: AppOrientation.videoFullscreen,
      builder: (context, fullscreen, child) {
        final mq = MediaQuery.of(context);
        final width = fullscreen ? mq.size.width : math.min(mq.size.width, maxWidth);
        return ColoredBox(
          color: dark ? Colors.black : const Color(0xFFE8E8E8),
          child: Center(
            child: SizedBox(
              width: width,
              // Screens that measure the window see the column they are drawn in.
              child: MediaQuery(data: mq.copyWith(size: Size(width, mq.size.height)), child: child!),
            ),
          ),
        );
      },
      child: child,
    );
  }
}
