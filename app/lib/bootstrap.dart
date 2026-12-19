import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' as widgets show runApp;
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
import 'models/explain_dictation.dart' show DictationLimitException;
import 'models/learning.dart' show WordLimitException;
import 'models/premium.dart' show DeviceLimitException, DeviceRemovalLimitException, PremiumRequiredException, TranslateLimitException;
import 'widgets/config_error_app.dart';
import 'core/platform/app_platform.dart';

/// The platform pieces [bootstrap] starts the app with. Every one defaults to the
/// real thing; tests on the Dart VM replace the ones that only exist on a device or
/// in a browser (Firebase, plugins, runApp).
class AppBoot {
  const AppBoot({
    this.isStatic,
    this.releaseMode = kReleaseMode,
    this.installSecrets,
    this.openStore,
    this.loadDevice,
    this.initFirebase,
    this.firebaseAuth,
    this.firebasePush,
    this.apiDio,
    this.runApp = widgets.runApp,
    this.now = DateTime.now,
  });

  /// Static snapshot build (no backend); default [AppConfig.isStatic].
  final bool? isStatic;

  /// A store build ([kReleaseMode]): stops without Firebase instead of running as a dev guest.
  final bool releaseMode;

  /// Default [InstallSecrets.forThisDevice].
  final Future<InstallSecrets?> Function()? installSecrets;

  /// Default [LocalStore.open].
  final Future<LocalStore> Function(InstallSecrets? secrets)? openStore;

  /// Default [DeviceIdentity.load].
  final Future<DeviceIdentity> Function(LocalStore local)? loadDevice;

  /// Default [FirebaseSetup.initialize].
  final Future<bool> Function()? initFirebase;

  /// Default [FirebaseAuthService].
  final AuthService Function(Future<void> Function(String guestToken) onMerge)? firebaseAuth;

  /// Default [FirebasePushMessaging].
  final PushMessaging Function()? firebasePush;

  /// The API's HTTP client; default [ApiRepository]'s own.
  final Dio? apiDio;

  final void Function(Widget app) runApp;
  final DateTime Function() now;
}

/// Starts the app: storage, repositories, auth, push and Premium, then the UI.
/// Returns the app's provider container (null when the build stops with a
/// configuration error).
Future<ProviderContainer?> bootstrap([AppBoot boot = const AppBoot()]) async {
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
  final secrets = await (boot.installSecrets ?? InstallSecrets.forThisDevice)();
  final local = await (boot.openStore ?? (s) => LocalStore.open(secrets: s))(secrets);
  // Streak (wave 2): watch time is counted when the player's progress is saved.
  late final ProviderContainer container;
  void onWatched(double seconds) => container.read(streakProvider.notifier).recordActivity(ActivityKind.watch, seconds: seconds);

  AuthService auth;
  SoloRepository repo;
  PushMessaging push = const NoPushMessaging();
  if (boot.isStatic ?? AppConfig.isStatic) {
    auth = LocalAuthService(local);
    repo = StaticRepository(local, onWatched: onWatched);
  } else {
    // Wave 3: the device id/name the server uses for the 3-device Premium limit.
    final device = await (boot.loadDevice ?? DeviceIdentity.load)(local);
    if (await (boot.initFirebase ?? FirebaseSetup.initialize)()) {
      if (!AppPlatform.isWeb) push = (boot.firebasePush ?? FirebasePushMessaging.new)();
      late final ApiRepository api;
      Future<void> onMerge(String guestToken) => mergeGuestReliably(api, local, guestToken);
      auth = (boot.firebaseAuth ?? (m) => FirebaseAuthService(onMerge: m))(onMerge);
      api = ApiRepository(auth, dio: boot.apiDio, onWatched: onWatched, device: device);
      repo = api;
      final pending = local.pendingMerge;
      if (pending != null) {
        if (boot.now().difference(pending.$2) < const Duration(minutes: 55)) {
          unawaited(mergeGuestReliably(api, local, pending.$1));
        } else {
          unawaited(local.setPendingMerge(null));
        }
      }
    } else if (boot.releaseMode) {
      // A store build without Firebase would sell Premium to anonymous guests and never
      // deliver a push: stop with a clear message instead (app/README.md, "Firebase").
      boot.runApp(const ConfigErrorApp(message: FirebaseSetup.notConfiguredMessage));
      return null;
    } else {
      // Debug/profile build without Firebase: dev backend with guest tokens.
      auth = LocalAuthService(local);
      repo = ApiRepository(auth, dio: boot.apiDio, onWatched: onWatched, device: device);
    }
  }

  // Invites and share links (wave 3): the API's, or the preview's own long links.
  final growth = repo is ApiRepository ? ApiGrowthRepository(repo.http) : StaticGrowthRepository(base: appBaseUri()?.toString() ?? AppConfig.shareBase);

  container = ProviderContainer(
    // Something that does not exist (a mistyped link) is not fetched again and
    // again behind a spinner (QA round 4 #5); other failures keep Riverpod's retry.
    retry: appRetry,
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
  boot.runApp(UncontrolledProviderScope(container: container, child: const SoloTubeApp()));
  return container;
}

/// Riverpod's retry for the app: something that does not exist, or a request the
/// server refused (4xx: not a dictionary word, today's limit reached), is not
/// fetched again; a request timeout and server or network trouble are.
Duration? appRetry(int count, Object error) {
  if (error is NotFoundException || _refusal(error)) return null;
  final status = error is DioException ? error.response?.statusCode : null;
  if (status != null && status >= 400 && status < 500 && status != 408) return null;
  return ProviderContainer.defaultRetry(count, error);
}

/// The server's typed answers that asking again cannot change today.
bool _refusal(Object e) =>
    e is PremiumRequiredException ||
    e is TranslateLimitException ||
    e is DictationLimitException ||
    e is WordLimitException ||
    e is DeviceLimitException ||
    e is DeviceRemovalLimitException;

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
