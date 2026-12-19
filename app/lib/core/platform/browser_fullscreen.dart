// Browser fullscreen (Fullscreen API) on the web; a no-op elsewhere.
export 'browser_fullscreen_stub.dart' if (dart.library.js_interop) 'browser_fullscreen_web.dart';
