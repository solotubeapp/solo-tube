import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'core/providers.dart';
import 'features/auth/otp_screen.dart';
// Search, channels & new-video notifications (wave 2)
import 'features/channels/channel_screen.dart';
import 'features/channels/following_screen.dart';
import 'features/notifications/notif_permission_screen.dart';
import 'features/notifications/notifications_screen.dart';
import 'features/search/search_screen.dart';
import 'features/auth/sign_in_screen.dart';
import 'features/home/home_screen.dart';
import 'features/onboarding/language_screen.dart';
import 'features/onboarding/level_screen.dart';
import 'features/onboarding/topics_screen.dart';
import 'features/onboarding/welcome_screen.dart';
import 'features/player/player_screen.dart';
import 'features/profile/profile_screen.dart';
import 'features/shell/main_shell.dart';
import 'features/words/words_screen.dart';
import 'theme/app_theme.dart';

const _public = ['/welcome', '/onboarding', '/signin'];

final routerProvider = Provider<GoRouter>((ref) {
  final onboarded = ValueNotifier<bool>(ref.read(profileProvider).onboarded);
  ref.listen(profileProvider.select((p) => p.onboarded), (_, v) => onboarded.value = v);
  ref.onDispose(onboarded.dispose);

  return GoRouter(
    initialLocation: '/home',
    refreshListenable: onboarded,
    redirect: (context, state) {
      final loc = state.matchedLocation;
      final isPublic = _public.any(loc.startsWith);
      if (!onboarded.value && !isPublic) return '/welcome';
      if (onboarded.value && (loc == '/welcome' || loc.startsWith('/onboarding'))) return '/home';
      return null;
    },
    routes: [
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
      GoRoute(
        path: '/watch/:id',
        builder: (_, s) => PlayerScreen(
          key: ValueKey(s.pathParameters['id']),
          videoId: s.pathParameters['id']!,
          startAt: double.tryParse(s.uri.queryParameters['t'] ?? '') ?? 0,
        ),
      ),
      // Search, channels & new-video notifications (wave 2)
      GoRoute(path: '/search', builder: (_, s) => SearchScreen(initialQuery: s.uri.queryParameters['q'] ?? '')),
      GoRoute(path: '/notifications', builder: (_, _) => const NotificationsScreen()),
      GoRoute(
        path: '/notifications/permission',
        builder: (_, s) => NotifPermissionScreen(channelTitle: s.uri.queryParameters['channel']),
      ),
      GoRoute(path: '/following', builder: (_, _) => const FollowingScreen()),
      GoRoute(
        path: '/channel/:id',
        builder: (_, s) => ChannelScreen(key: ValueKey(s.pathParameters['id']), channelId: s.pathParameters['id']!),
      ),
      StatefulShellRoute.indexedStack(
        builder: (_, _, shell) => MainShell(shell: shell),
        branches: [
          StatefulShellBranch(
            routes: [GoRoute(path: '/home', builder: (_, _) => const HomeScreen())],
          ),
          StatefulShellBranch(
            routes: [GoRoute(path: '/clips', builder: (_, _) => const ClipsScreen())],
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
});

class SoloTubeApp extends ConsumerWidget {
  const SoloTubeApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return MaterialApp.router(
      title: 'Solo Tube',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      themeMode: ThemeMode.dark,
      routerConfig: ref.watch(routerProvider),
      builder: kIsWeb
          // On a wide browser window, show the app at phone width.
          ? (context, child) => ColoredBox(
              color: Colors.black,
              child: Center(
                child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 480), child: child),
              ),
            )
          : null,
    );
  }
}
