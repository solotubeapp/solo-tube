/// The browser's session history (web only).
abstract class BrowserHistory {
  /// The page's history, or null where there is none (native apps).
  static BrowserHistory? platform() => null;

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
