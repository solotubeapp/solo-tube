import 'browser_host.dart';

/// The browser's session history (web only).
abstract class BrowserHistory {
  static final _pages = Expando<BrowserHistory>();

  /// The page's history, or null where there is none (native apps). One per page,
  /// so every BackTrap shares one popstate listener (and its order).
  static BrowserHistory? platform() {
    final host = BrowserHost.instance;
    if (host == null) return null;
    return _pages[host] ??= HostHistory(host);
  }

  /// Adds an entry with the current address and state on top of the current one.
  void pushDuplicate();

  /// Goes one entry back.
  void back();

  /// Calls [onPop] when the learner (or [back]) moves through history; when it
  /// returns true the navigation is hidden from the rest of the page.
  void listen(bool Function() onPop);

  void unlisten();

  /// The current address.
  String get location;
}

/// [BrowserHistory] on a page's [BrowserHost].
class HostHistory implements BrowserHistory {
  HostHistory(this._host);
  final BrowserHost _host;
  void Function()? _stop;

  @override
  void pushDuplicate() => _host.pushDuplicateState();

  @override
  void back() => _host.historyBack();

  @override
  String get location => _host.locationHref;

  @override
  void listen(bool Function() onPop) {
    unlisten();
    _stop = _host.listenPopState(onPop);
  }

  @override
  void unlisten() {
    _stop?.call();
    _stop = null;
  }
}
