// Direct calls into the web YouTube player; a no-op (returns false) elsewhere.
export 'yt_direct_stub.dart' if (dart.library.js_interop) 'yt_direct_web.dart';
