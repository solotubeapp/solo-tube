import 'dart:typed_data';

import 'browser_host_stub.dart' if (dart.library.js_interop) 'browser_host_web.dart' as adapter;

/// The page's browser, reached through `package:web` (browser_host_web.dart).
///
/// This is the app's only door to the browser: every method is one direct DOM or
/// Web API call, with no decisions of its own. What the app does with the answers
/// (fallbacks, error handling, which element to touch) lives in plain Dart beside
/// the callers (web_url.dart, web_share.dart, yt_direct.dart...), where tests on the
/// Dart VM run it against a fake host.
abstract class BrowserHost {
  /// The page's browser; null off the web (the native apps, VM tests).
  static BrowserHost? instance = adapter.pageBrowserHost();

  // Address ------------------------------------------------------------------

  /// `document.baseURI`: the `<base href>` resolved against the page.
  String get baseUri;

  /// `location.hash`, with its `#`.
  String get locationHash;

  /// `location.href`.
  String get locationHref;

  /// `history.replaceState(null, '', url)`.
  void replaceUrl(String url);

  // History ------------------------------------------------------------------

  /// `history.pushState(history.state, '', location.href)`.
  void pushDuplicateState();

  /// `history.back()`.
  void historyBack();

  /// Listens to `popstate` on window in the capture phase; when [onPop] returns
  /// true the event's `stopImmediatePropagation()` is called. Returns the function
  /// that stops listening.
  void Function() listenPopState(bool Function() onPop);

  // Network ------------------------------------------------------------------

  /// `navigator.onLine`.
  bool get onLine;

  /// The window's events of [type] ('online', 'offline'...), as they come.
  Stream<void> windowEvents(String type);

  // Screen and fullscreen ----------------------------------------------------

  /// `screen.width` and `screen.height`, in CSS pixels.
  ({double width, double height}) get screenSize;

  /// `document.fullscreenEnabled`.
  bool get fullscreenEnabled;

  /// Whether `document.fullscreenElement` is set.
  bool get inFullscreen;

  /// `document.documentElement.requestFullscreen()`; throws when there is no root.
  Future<void> requestFullscreen();

  /// `document.exitFullscreen()`.
  void exitFullscreen();

  /// `screen.orientation.lock('landscape')`.
  Future<void> lockLandscape();

  /// `screen.orientation.unlock()`.
  void unlockOrientation();

  /// The document's events of [type] ('fullscreenchange'...).
  Stream<void> documentEvents(String type);

  // Sharing and files --------------------------------------------------------

  /// Whether `navigator` has a member named [name] ('share', 'canShare').
  bool navigatorHas(String name);

  /// `navigator.canShare(...)` for a file built from [file] (with [title], [text]).
  bool canShareFile(BrowserFile file, {required String title, required String text});

  /// `navigator.share(...)`; [url] and [file] are left out when null. Throws what
  /// the browser throws (an `AbortError` when the learner closes the sheet).
  Future<void> share({required String title, required String text, String? url, BrowserFile? file});

  /// `URL.createObjectURL(new Blob([bytes], {type: mime}))`.
  String createObjectUrl(Uint8List bytes, String mime);

  /// `URL.revokeObjectURL(url)`.
  void revokeObjectUrl(String url);

  /// Adds a hidden `<a href=url download=name>` to the body, clicks it and removes it.
  void clickDownload(String url, String name);

  // YouTube's player frames --------------------------------------------------

  /// The page's iframes whose (same-origin) document has an element with id
  /// [elementId], in document order.
  List<PlayerFrame> framesWithElement(String elementId);
}

/// A file for the Web Share API or a download.
class BrowserFile {
  const BrowserFile({required this.bytes, required this.name, required this.mime});
  final Uint8List bytes;
  final String name;
  final String mime;
}

/// A same-origin iframe that holds a YouTube IFrame API player (youtube_player_iframe's
/// page), through [BrowserHost.framesWithElement].
abstract class PlayerFrame {
  /// Whether the frame's window has a `player` object.
  bool get hasPlayer;

  /// Whether `player` has a member named [method].
  bool playerHas(String method);

  /// `player[method](...args)`, or with [field] that result's `[field]`, turned
  /// into Dart (`dartify`). Objects come from the frame's own JavaScript realm, which
  /// `dartify` doesn't take for plain objects: read their fields through [field].
  Object? callPlayer(String method, List<Object> args, {String? field});

  /// Whether the frame's window has a member named [name].
  bool windowHas(String name);

  /// `window[name](...args)` in the frame.
  void callWindow(String name, List<Object> args);

  /// Sets CSS `pointer-events` to [value] on the iframe, the element [elementId] in
  /// it, every iframe inside it, its body and its root element.
  void setPointerEvents(String elementId, String value);
}
