/// Build-time configuration (pass with --dart-define).
abstract final class AppConfig {
  /// Base URL of the Go API, e.g. https://api.watchsolotube.com
  static const apiBase = String.fromEnvironment('API_BASE', defaultValue: 'http://localhost:8080');

  /// "api" talks to the backend; "static" reads a published snapshot (web preview
  /// without a backend: guest mode, data under [staticBase]).
  static const dataSource = String.fromEnvironment('DATA_SOURCE', defaultValue: 'api');

  /// Where the static snapshot lives (relative to the web app by default).
  static const staticBase = String.fromEnvironment('STATIC_BASE', defaultValue: 'data');

  static bool get isStatic => dataSource == 'static';
}
