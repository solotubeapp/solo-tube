import 'package:flutter/foundation.dart';
import 'platform/app_platform.dart';

/// Build-time configuration (pass with --dart-define).
abstract final class AppConfig {
  /// Base URL of the Go API, e.g. https://api.watchsolotube.com (--dart-define=API_BASE).
  /// Without it, the local dev backend: http://localhost:8080, or on Android
  /// http://10.0.2.2:8080, the host machine as the emulator sees it (debug builds allow
  /// plain HTTP to these hosts only; android/app/src/debug).
  static String get apiBase => devApiBase(_apiBase, platform: AppPlatform.isWeb ? null : defaultTargetPlatform);
  static const _apiBase = String.fromEnvironment('API_BASE');

  @visibleForTesting
  static String devApiBase(String configured, {TargetPlatform? platform}) {
    if (configured.isNotEmpty) return configured;
    return platform == TargetPlatform.android ? 'http://10.0.2.2:8080' : 'http://localhost:8080';
  }

  /// "api" talks to the backend; "static" reads a published snapshot (web preview
  /// without a backend: guest mode, data under [staticBase]).
  static const dataSource = String.fromEnvironment('DATA_SOURCE', defaultValue: 'api');

  /// Where the static snapshot lives (relative to the web app by default).
  static const staticBase = String.fromEnvironment('STATIC_BASE', defaultValue: 'data');

  /// Public site of share and invite links (`<shareBase>/i/<code>`, `/s/<id>`) and of
  /// the web app they fall back to. Switch to https://watchsolotube.com once the
  /// domain is live (and set the same host in the iOS/Android link config).
  static const shareBase = String.fromEnvironment('SHARE_BASE', defaultValue: 'https://solotube-preview.web.app');

  static bool get isStatic => dataSource == 'static';

  /// Preview builds without Firebase: show every sign-in option (they explain that
  /// sign-in isn't available yet) so the full sign-in design can be reviewed.
  static const signInPreview = bool.fromEnvironment('SIGNIN_PREVIEW');

  /// Public site for links shown in the app (Terms, Privacy). The domain will be
  /// watchsolotube.com; until then the preview host.
  static const siteBase = String.fromEnvironment('SITE_BASE', defaultValue: 'https://solotube-preview.web.app');

  /// The Android application id (Google Play subscription management links).
  static const androidPackage = String.fromEnvironment('ANDROID_PACKAGE', defaultValue: 'com.solotube.solo_tube');

  /// The app's store pages, for the web's "Get Premium in the app" sheet. Empty until
  /// the app is published (the buttons then say "Coming soon"); pass e.g.
  /// `--dart-define=APP_STORE_URL=https://apps.apple.com/app/id123` and
  /// `--dart-define=PLAY_STORE_URL=https://play.google.com/store/apps/details?id=com.solotube.solo_tube`.
  static const appStoreUrl = String.fromEnvironment('APP_STORE_URL');
  static const playStoreUrl = String.fromEnvironment('PLAY_STORE_URL');
}
