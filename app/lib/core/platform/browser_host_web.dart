// The browser side of [BrowserHost]: one DOM or Web API call per member, nothing
// else. Compiles only for the web (dart:js_interop); tested in a real browser by
// test/web/browser_host_web_test.dart (`flutter test --platform chrome`).
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'browser_host.dart';

BrowserHost? pageBrowserHost() => _WebHost();

class _WebHost implements BrowserHost {
  @override
  String get baseUri => web.document.baseURI;

  @override
  String get locationHash => web.window.location.hash;

  @override
  String get locationHref => web.window.location.href;

  @override
  void replaceUrl(String url) => web.window.history.replaceState(null, '', url);

  @override
  void pushDuplicateState() {
    final h = web.window.history;
    // The same state, so Flutter's own history bookkeeping (serial count) agrees.
    h.pushState(h.state, '', web.window.location.href);
  }

  @override
  void historyBack() => web.window.history.back();

  @override
  void Function() listenPopState(bool Function() onPop) {
    // Capture on window runs before Flutter's own popstate listener, so a handled
    // Back never reaches the router.
    final f = ((web.Event e) {
      if (onPop()) e.stopImmediatePropagation();
    }).toJS;
    web.window.addEventListener('popstate', f, web.AddEventListenerOptions(capture: true));
    return () => web.window.removeEventListener('popstate', f, web.EventListenerOptions(capture: true));
  }

  @override
  bool get onLine => web.window.navigator.onLine;

  @override
  Stream<void> windowEvents(String type) => web.EventStreamProvider<web.Event>(type).forTarget(web.window);

  @override
  ({double width, double height}) get screenSize => (width: web.window.screen.width.toDouble(), height: web.window.screen.height.toDouble());

  @override
  bool get fullscreenEnabled => web.document.fullscreenEnabled;

  @override
  bool get inFullscreen => web.document.fullscreenElement != null;

  @override
  Future<void> requestFullscreen() => web.document.documentElement!.requestFullscreen().toDart;

  @override
  void exitFullscreen() => web.document.exitFullscreen();

  @override
  Future<void> lockLandscape() => web.window.screen.orientation.lock('landscape').toDart;

  @override
  void unlockOrientation() => web.window.screen.orientation.unlock();

  @override
  Stream<void> documentEvents(String type) => web.EventStreamProvider<web.Event>(type).forTarget(web.document);

  @override
  bool navigatorHas(String name) => (web.window.navigator as JSObject).has(name);

  web.File _file(BrowserFile f) => web.File([f.bytes.toJS].toJS, f.name, web.FilePropertyBag(type: f.mime));

  @override
  bool canShareFile(BrowserFile file, {required String title, required String text}) =>
      web.window.navigator.canShare(web.ShareData(files: [_file(file)].toJS, title: title, text: text));

  @override
  Future<void> share({required String title, required String text, String? url, BrowserFile? file}) {
    final data = web.ShareData(title: title, text: text);
    if (url != null) data.url = url;
    if (file != null) data.files = [_file(file)].toJS;
    return web.window.navigator.share(data).toDart;
  }

  @override
  String createObjectUrl(Uint8List bytes, String mime) => web.URL.createObjectURL(web.Blob([bytes.toJS].toJS, web.BlobPropertyBag(type: mime)));

  @override
  void revokeObjectUrl(String url) => web.URL.revokeObjectURL(url);

  @override
  void clickDownload(String url, String name) {
    final a = web.HTMLAnchorElement()
      ..href = url
      ..download = name
      ..style.display = 'none';
    web.document.body!.append(a);
    a.click();
    a.remove();
  }

  @override
  List<PlayerFrame> framesWithElement(String elementId) {
    final frames = web.document.querySelectorAll('iframe');
    return [
      for (var i = 0; i < frames.length; i++)
        if ((frames.item(i)! as web.HTMLIFrameElement).contentDocument?.getElementById(elementId) != null)
          _WebFrame(frames.item(i)! as web.HTMLIFrameElement),
    ];
  }
}

class _WebFrame implements PlayerFrame {
  _WebFrame(this._frame);
  final web.HTMLIFrameElement _frame;

  JSObject get _window => _frame.contentWindow! as JSObject;
  JSObject get _player => _window['player']! as JSObject;

  @override
  bool get hasPlayer => _window['player'].isA<JSObject>();

  @override
  bool playerHas(String method) => _player.has(method);

  @override
  Object? callPlayer(String method, List<Object> args, {String? field}) {
    final result = _player.callMethodVarArgs<JSAny?>(method.toJS, [for (final a in args) a.jsify()]);
    return (field == null || !result.isA<JSObject>() ? result : (result as JSObject)[field]).dartify();
  }

  @override
  bool windowHas(String name) => _window.has(name);

  @override
  void callWindow(String name, List<Object> args) => _window.callMethodVarArgs<JSAny?>(name.toJS, [for (final a in args) a.jsify()]);

  @override
  void setPointerEvents(String elementId, String value) {
    final doc = _frame.contentDocument!;
    _frame.style.pointerEvents = value;
    (doc.getElementById(elementId)! as web.HTMLElement).style.pointerEvents = value;
    final kids = doc.querySelectorAll('iframe');
    for (var j = 0; j < kids.length; j++) {
      (kids.item(j)! as web.HTMLElement).style.pointerEvents = value;
    }
    doc.body?.style.pointerEvents = value;
    // The plugin's page sets pointer-events on <html> (PlayerParams.pointerEvents)
    // and the rest inherits it.
    (doc.documentElement! as web.HTMLElement).style.pointerEvents = value;
  }
}
