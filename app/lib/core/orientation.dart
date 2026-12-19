import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Screen orientation policy of the native apps (review #6): every screen is
/// designed for portrait, so the app stays upright; only the player's fullscreen
/// turns the picture sideways. Info.plist / AndroidManifest still list landscape so
/// the player is allowed to rotate; this code decides when.
///
/// The web leaves orientation to the browser (see browser_fullscreen_web.dart).
abstract final class AppOrientation {
  static const portrait = [DeviceOrientation.portraitUp];
  static const fullscreenVideo = [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight];

  /// Whether this platform's orientation is set by the app (tests turn it on).
  @visibleForTesting
  static bool? appControlsOverride;
  static bool get _appControls => appControlsOverride ?? !kIsWeb;

  /// The normal state: portrait. Called at start-up.
  static Future<void> lockPortrait() async {
    if (!_appControls) return;
    await SystemChrome.setPreferredOrientations(portrait);
  }

  /// The player's fullscreen: landscape, system bars hidden until swiped in.
  static Future<void> enterVideoFullscreen() async {
    if (!_appControls) return;
    await SystemChrome.setPreferredOrientations(fullscreenVideo);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  /// Back from the player's fullscreen (or the player closed while in it):
  /// portrait again, system bars back.
  static Future<void> exitVideoFullscreen() async {
    if (!_appControls) return;
    await SystemChrome.setPreferredOrientations(portrait);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: SystemUiOverlay.values);
  }
}
