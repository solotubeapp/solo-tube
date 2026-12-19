import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// Asks the browser for real fullscreen where the Fullscreen API exists (desktop,
/// Android) and, there, for landscape. iPhone browsers offer neither for pages: the
/// player then asks the user to turn the phone sideways.
void requestBrowserFullscreen() {
  try {
    final root = web.document.documentElement;
    if (root == null) return;
    root
        .requestFullscreen()
        .toDart
        .then((_) {
          try {
            web.window.screen.orientation.lock('landscape').toDart.catchError((Object _) => null);
          } catch (_) {}
        })
        .catchError((Object _) => null);
  } catch (_) {}
}

void exitBrowserFullscreen() {
  try {
    if (web.document.fullscreenElement != null) {
      web.window.screen.orientation.unlock();
      web.document.exitFullscreen();
    }
  } catch (_) {}
}

/// Whether the browser can show the page fullscreen (not iPhone browsers).
bool browserFullscreenSupported() {
  try {
    return web.document.fullscreenEnabled;
  } catch (_) {
    return false;
  }
}

/// Calls [onExit] when the browser leaves fullscreen by itself: Android Chrome's
/// Back, Esc on a computer, a system gesture (QA round 5 Android M3). Returns the
/// function that stops listening.
void Function() onBrowserFullscreenExit(void Function() onExit) {
  var was = web.document.fullscreenElement != null;
  void onChange(web.Event _) {
    final now = web.document.fullscreenElement != null;
    if (was && !now) onExit();
    was = now;
  }

  final listener = onChange.toJS;
  web.document.addEventListener('fullscreenchange', listener);
  return () => web.document.removeEventListener('fullscreenchange', listener);
}
