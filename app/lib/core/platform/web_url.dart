// The web app's base address and the move from hash (/#/words) to path (/words)
// URLs; no-ops on other platforms.
export 'web_url_stub.dart' if (dart.library.js_interop) 'web_url_web.dart';
