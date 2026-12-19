import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// The browser's session history (web only).
abstract class BrowserHistory {
  // One per page, so every BackTrap shares one popstate listener (and its order).
  static final BrowserHistory _instance = _WebHistory();
  static BrowserHistory? platform() => _instance;

  void pushDuplicate();
  void back();
  void listen(bool Function() onPop);
  void unlisten();

  /// The current address.
  String get location;
}

class _WebHistory implements BrowserHistory {
  JSFunction? _listener;

  @override
  void pushDuplicate() {
    final h = web.window.history;
    // The same state, so Flutter's own history bookkeeping (serial count) agrees.
    h.pushState(h.state, '', web.window.location.href);
  }

  @override
  void back() => web.window.history.back();

  @override
  String get location => web.window.location.href;

  @override
  void listen(bool Function() onPop) {
    unlisten();
    // Capture on window runs before Flutter's own popstate listener, so a handled
    // Back never reaches the router.
    final f = ((web.Event e) {
      if (onPop()) e.stopImmediatePropagation();
    }).toJS;
    _listener = f;
    web.window.addEventListener('popstate', f, web.AddEventListenerOptions(capture: true));
  }

  @override
  void unlisten() {
    final f = _listener;
    if (f == null) return;
    web.window.removeEventListener('popstate', f, web.EventListenerOptions(capture: true));
    _listener = null;
  }
}
