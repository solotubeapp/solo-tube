import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'platform/app_platform.dart';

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
  static bool get _appControls => appControlsOverride ?? !AppPlatform.isWeb;

  /// True while the native player is in fullscreen: the app then uses the whole
  /// window even on a tablet (AppFrame caps the width of everything else).
  static final videoFullscreen = ValueNotifier<bool>(false);

  /// The normal state: portrait, drawn edge to edge behind transparent system bars
  /// (Android 15+ enforces edge-to-edge for apps targeting SDK 35+; declaring it keeps
  /// older Android versions the same). Called at start-up.
  ///
  /// Tablets and unfolded foldables (600 dp+) ignore the portrait request on Android 16+.
  static Future<void> lockPortrait() async {
    if (!_appControls) return;
    await SystemChrome.setPreferredOrientations(portrait);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  /// The player's fullscreen: landscape, system bars hidden until swiped in.
  static Future<void> enterVideoFullscreen() async {
    videoFullscreen.value = true;
    if (!_appControls) return;
    await SystemChrome.setPreferredOrientations(fullscreenVideo);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  /// Back from the player's fullscreen (or the player closed while in it):
  /// portrait again, system bars back, edge to edge as at start (`manual` could leave
  /// the navigation bar opaque or shift the layout under SDK 35+ edge-to-edge).
  static Future<void> exitVideoFullscreen() async {
    videoFullscreen.value = false;
    if (!_appControls) return;
    await SystemChrome.setPreferredOrientations(portrait);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }
}
