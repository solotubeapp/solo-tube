import 'dart:async';

import 'browser_host.dart';

/// Asks the browser for real fullscreen where the Fullscreen API exists (desktop,
/// Android) and, there, for landscape. iPhone browsers offer neither for pages: the
/// player then asks the user to turn the phone sideways. Nothing off the web, where
/// the native apps use the player's own fullscreen.
void requestBrowserFullscreen() {
  final host = BrowserHost.instance;
  if (host == null) return;
  Future<void> run() async {
    await host.requestFullscreen();
    await host.lockLandscape();
  }

  // Asked at once, inside the learner's tap (the browser wants a user gesture). A
  // refused request or orientation lock (desktop) is not an error: the player's own
  // full-screen layout stays.
  unawaited(Future.sync(run).catchError((Object _) {}));
}

void exitBrowserFullscreen() {
  final host = BrowserHost.instance;
  if (host == null) return;
  try {
    if (host.inFullscreen) {
      host.unlockOrientation();
      host.exitFullscreen();
    }
  } catch (_) {}
}

/// Whether the browser can show the page fullscreen (not iPhone browsers).
bool browserFullscreenSupported() {
  try {
    return BrowserHost.instance?.fullscreenEnabled ?? false;
  } catch (_) {
    return false;
  }
}

/// Calls [onExit] when the browser leaves fullscreen by itself: Android Chrome's
/// Back, Esc on a computer, a system gesture (QA round 5 Android M3). Returns the
/// function that stops listening.
void Function() onBrowserFullscreenExit(void Function() onExit) {
  final host = BrowserHost.instance;
  if (host == null) return () {};
  var was = host.inFullscreen;
  final sub = host.documentEvents('fullscreenchange').listen((_) {
    final now = host.inFullscreen;
    if (was && !now) onExit();
    was = now;
  });
  return sub.cancel;
}
