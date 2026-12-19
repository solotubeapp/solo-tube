import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'auth/auth_service.dart';
import 'auth/firebase_auth_service.dart';
import 'auth/local_auth.dart';
import 'core/config.dart';
import 'core/device_identity.dart';
import 'core/growth.dart';
import 'core/orientation.dart';
import 'core/platform/web_url.dart';
import 'core/platform/youtube_embed.dart' show precachePlayerHtml;
import 'core/providers.dart';
import 'core/streak.dart';
import 'data/api_repository.dart';
import 'data/growth_repository.dart';
import 'data/install_secrets.dart';
import 'data/local_store.dart';
import 'data/repository.dart';
import 'data/static_repository.dart';
// Search, channels & new-video notifications (wave 2)
import 'features/channels/follow_controller.dart';
import 'features/notifications/notifications_controller.dart';
import 'features/notifications/push_messaging.dart';
// Premium, in-app purchase, devices (wave 3)
import 'features/premium/premium_startup.dart';
import 'firebase_options.dart';
import 'widgets/config_error_app.dart';
import 'core/platform/app_platform.dart';

// coverage:ignore-start
// The process bootstrap: Firebase, platform plugins and runApp do not exist in
// `flutter test`. It is run by integration_test/ on devices; the pieces it wires
// (repositories, auth, push, Premium startup, the router) have their own tests.
Future<void> main() async {
  // Web: real paths (/words, /channel/xyz) instead of /#/words; hosting serves
  // index.html for every path. Old hash links are rewritten before the router starts.
  redirectLegacyHashUrl();
  usePathUrlStrategy();
  WidgetsFlutterBinding.ensureInitialized();
  // Native apps: portrait everywhere; the player's fullscreen turns sideways (review #6).
  unawaited(AppOrientation.lockPortrait());
  // Wave 3 (offline): the web loads the player's page on first use; keep it now.
  if (AppPlatform.isWeb) unawaited(precachePlayerHtml());
  // Android: this install's device id/key live in a file Auto Backup never copies.
  final local = await LocalStore.open(secrets: await InstallSecrets.forThisDevice());
  // Streak (wave 2): watch time is counted when the player's progress is saved.
  late final ProviderContainer container;
  void onWatched(double seconds) => container.read(streakProvider.notifier).recordActivity(ActivityKind.watch, seconds: seconds);

  AuthService auth;
  SoloRepository repo;
  PushMessaging push = const NoPushMessaging();
  if (AppConfig.isStatic) {
    auth = LocalAuthService(local);
    repo = StaticRepository(local, onWatched: onWatched);
  } else {
    // Wave 3: the device id/name the server uses for the 3-device Premium limit.
    final device = await DeviceIdentity.load(local);
    if (await FirebaseSetup.initialize()) {
      if (!AppPlatform.isWeb) push = FirebasePushMessaging();
      late final ApiRepository api;
      auth = FirebaseAuthService(onMerge: (guestToken) => mergeGuestReliably(api, local, guestToken));
      api = ApiRepository(auth, onWatched: onWatched, device: device);
      repo = api;
      final pending = local.pendingMerge;
      if (pending != null) {
        if (DateTime.now().difference(pending.$2) < const Duration(minutes: 55)) {
          unawaited(mergeGuestReliably(api, local, pending.$1));
        } else {
          unawaited(local.setPendingMerge(null));
        }
      }
    } else if (kReleaseMode) {
      // A store build without Firebase would sell Premium to anonymous guests and never
      // deliver a push: stop with a clear message instead (app/README.md, "Firebase").
      runApp(const ConfigErrorApp(message: FirebaseSetup.notConfiguredMessage));
      return;
    } else {
      // Debug/profile build without Firebase: dev backend with guest tokens.
      auth = LocalAuthService(local);
      repo = ApiRepository(auth, onWatched: onWatched, device: device);
    }
  }

  // Invites and share links (wave 3): the API's, or the preview's own long links.
  final growth = repo is ApiRepository ? ApiGrowthRepository(repo.http) : StaticGrowthRepository(base: appBaseUri()?.toString() ?? AppConfig.shareBase);

  container = ProviderContainer(
    // Something that does not exist (a mistyped link) is not fetched again and
    // again behind a spinner (QA round 4 #5); other failures keep Riverpod's retry.
    retry: (count, error) => error is NotFoundException ? null : ProviderContainer.defaultRetry(count, error),
    overrides: [
      localStoreProvider.overrideWithValue(local),
      growthRepositoryProvider.overrideWithValue(growth),
      authServiceProvider.overrideWithValue(auth),
      repositoryProvider.overrideWithValue(repo),
      pushMessagingProvider.overrideWithValue(push),
    ],
  );
  // Search, channels & new-video notifications (wave 2): follows open the notification
  // pre-permission screen, tapped pushes open their video, sign-ins move the push token.
  container.read(followControllerProvider.notifier).open = (location) => container.read(routerProvider).push(location);
  final pushController = container.read(pushControllerProvider.notifier)..router = container.read(routerProvider);
  unawaited(pushController.start());
  auth.changes.map((a) => a.uid).distinct().skip(1).listen((_) => pushController.onAccountChanged());
  // Premium (wave 3): store purchases from launch, entitlement refreshes, device limit.
  PremiumStartup(container, router: () => container.read(routerProvider)).start(auth);
  // Returning users: make sure the guest identity exists and the profile is synced.
  if (local.onboarded) unawaited(container.read(profileProvider.notifier).syncToServer());

  // Pushed screens (the player) get their own URL on web, so a reload or a shared
  // link reopens the same video.
  GoRouter.optionURLReflectsImperativeAPIs = true;
  runApp(UncontrolledProviderScope(container: container, child: const SoloTubeApp()));
}
// coverage:ignore-end

/// Moves a guest's history into the account they just signed in to. Sign-in never
/// fails because of it: on network trouble it retries, and if the server still can't
/// be reached the merge is kept and retried on the next launch.
Future<void> mergeGuestReliably(ApiRepository api, LocalStore local, String guestToken) async {
  await local.setPendingMerge(guestToken);
  for (var attempt = 0; attempt < 3; attempt++) {
    try {
      await api.mergeGuest(guestToken);
      await local.setPendingMerge(null);
      return;
    } catch (e) {
      // 4xx: the token is invalid or already merged; retrying won't help.
      final status = e is DioException ? e.response?.statusCode : null;
      if (status != null && status >= 400 && status < 500) {
        await local.setPendingMerge(null);
        return;
      }
      await Future<void>.delayed(Duration(seconds: 2 << attempt));
    }
  }
}
