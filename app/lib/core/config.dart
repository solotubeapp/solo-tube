/// Build-time configuration (pass with --dart-define).
abstract final class AppConfig {
  /// Base URL of the Go API, e.g. https://api.watchsolotube.com
  static const apiBase = String.fromEnvironment('API_BASE', defaultValue: 'http://localhost:8080');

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
}
