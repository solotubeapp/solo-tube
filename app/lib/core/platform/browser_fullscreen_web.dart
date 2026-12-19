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
