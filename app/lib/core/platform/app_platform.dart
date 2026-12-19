import 'package:flutter/foundation.dart';

/// Where the app runs. Logic reads [isWeb] rather than [kIsWeb], which is a
/// compile-time constant: tests on the Dart VM set it to take the web branches
/// (with a fake [BrowserHost](browser_host.dart) for the browser itself).
abstract final class AppPlatform {
  /// Whether the app runs in a browser.
  static bool isWeb = kIsWeb;

  /// Puts [isWeb] back to the build's own value (tests).
  @visibleForTesting
  static void reset() => isWeb = kIsWeb;
}
