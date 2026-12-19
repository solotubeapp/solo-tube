/// Native apps use the player's own fullscreen; nothing to do here.
void requestBrowserFullscreen() {}

void exitBrowserFullscreen() {}

/// Whether the browser can show the page fullscreen (not iPhone browsers).
bool browserFullscreenSupported() => false;

/// Calls [onExit] when the browser leaves fullscreen by itself (its Back, Esc, a
/// system gesture). Returns the function that stops listening.
void Function() onBrowserFullscreenExit(void Function() onExit) => () {};
