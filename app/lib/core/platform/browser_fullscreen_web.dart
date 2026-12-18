import 'package:web/web.dart' as web;

/// Asks the browser for real fullscreen where the Fullscreen API exists (desktop,
/// Android). iPhone browsers don't offer it for pages; there the app's own
/// fullscreen layout is used on its own.
void requestBrowserFullscreen() {
  try {
    web.document.documentElement?.requestFullscreen();
  } catch (_) {}
}

void exitBrowserFullscreen() {
  try {
    if (web.document.fullscreenElement != null) web.document.exitFullscreen();
  } catch (_) {}
}
