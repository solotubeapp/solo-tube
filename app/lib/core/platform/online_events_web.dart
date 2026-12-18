import 'dart:async';

import 'package:web/web.dart' as web;

/// Whether the browser thinks it is online (navigator.onLine).
bool? browserOnline() => web.window.navigator.onLine;

/// The window's online/offline events.
Stream<bool>? browserOnlineChanges() {
  final on = web.EventStreamProviders.onlineEvent.forTarget(web.window).map((_) => true);
  final off = web.EventStreamProviders.offlineEvent.forTarget(web.window).map((_) => false);
  final c = StreamController<bool>.broadcast();
  StreamSubscription<bool>? a, b;
  c.onListen = () {
    a = on.listen(c.add);
    b = off.listen(c.add);
  };
  c.onCancel = () {
    a?.cancel();
    b?.cancel();
  };
  return c.stream;
}
