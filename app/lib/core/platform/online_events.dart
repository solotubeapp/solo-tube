import 'dart:async';

import 'browser_host.dart';

/// Whether the browser thinks it is online (navigator.onLine); null off the web
/// (unknown), where connectivity is learned from failed requests and probes.
bool? browserOnline() => BrowserHost.instance?.onLine;

/// The window's online (true) and offline (false) events; null off the web.
Stream<bool>? browserOnlineChanges() {
  final host = BrowserHost.instance;
  if (host == null) return null;
  final c = StreamController<bool>.broadcast();
  StreamSubscription<void>? on, off;
  c.onListen = () {
    on = host.windowEvents('online').listen((_) => c.add(true));
    off = host.windowEvents('offline').listen((_) => c.add(false));
  };
  c.onCancel = () {
    on?.cancel();
    off?.cancel();
  };
  return c.stream;
}
