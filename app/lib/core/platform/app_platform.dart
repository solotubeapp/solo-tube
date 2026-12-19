import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';

/// Where the app runs. Logic reads [isWeb] rather than [kIsWeb], which is a
/// compile-time constant: tests on the Dart VM set it to take the web branches
/// (with a fake [BrowserHost](browser_host.dart) for the browser itself).
abstract final class AppPlatform {
  /// Whether the app runs in a browser.
  static bool isWeb = kIsWeb;

  /// Whether the platform's store (App Store, Google Play) sells Premium here: the
  /// iOS and Android apps. Widget tests run as Android without the store plugin, so
  /// it is off under `flutter test` unless a test turns it on.
  static bool hasStore = _storeByDefault();

  static bool _storeByDefault() =>
      !kIsWeb && (defaultTargetPlatform == TargetPlatform.iOS || defaultTargetPlatform == TargetPlatform.android) && !Platform.environment.containsKey('FLUTTER_TEST');

  /// Puts [isWeb] and [hasStore] back to the build's own values (tests).
  @visibleForTesting
  static void reset() {
    isWeb = kIsWeb;
    hasStore = _storeByDefault();
  }
}
