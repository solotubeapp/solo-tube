// The browser's online/offline events (navigator.onLine); nothing off the web, where
// connectivity is learned from failed requests and probes.
export 'online_events_stub.dart' if (dart.library.js_interop) 'online_events_web.dart';
