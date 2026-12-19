import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/core/platform/app_platform.dart';
import 'package:solo_tube/core/platform/browser_host.dart';

/// Runs the rest of the test as the web app: [AppPlatform.isWeb] is true and the
/// browser is [host] (none when null). Both are put back after the test.
FakeBrowserHost? useWeb({FakeBrowserHost? host, bool web = true}) {
  final before = BrowserHost.instance;
  AppPlatform.isWeb = web;
  BrowserHost.instance = host;
  addTearDown(() {
    AppPlatform.reset();
    BrowserHost.instance = before;
  });
  return host;
}

/// A browser page in memory: records what the app asks of it.
class FakeBrowserHost implements BrowserHost {
  FakeBrowserHost({this.baseUri = 'https://app.test/', this.locationHash = '', this.locationHref = 'https://app.test/'});

  /// Set to make every member throw, as a page in a strange state would.
  Object? throwOnAll;
  void _maybeThrow() {
    final e = throwOnAll;
    if (e != null) throw e;
  }

  @override
  String baseUri;
  @override
  String locationHash;
  @override
  String locationHref;
  final replaced = <String>[];
  @override
  void replaceUrl(String url) => replaced.add(url);

  int pushes = 0, backs = 0;
  @override
  void pushDuplicateState() => pushes++;
  @override
  void historyBack() => backs++;
  final popListeners = <bool Function()>[];
  @override
  void Function() listenPopState(bool Function() onPop) {
    popListeners.add(onPop);
    return () => popListeners.remove(onPop);
  }

  /// A popstate: true if a listener stopped it.
  bool pop() => popListeners.toList().any((l) => l());

  @override
  bool onLine = true;
  final _window = <String, StreamController<void>>{};
  @override
  Stream<void> windowEvents(String type) => (_window[type] ??= StreamController<void>.broadcast()).stream;
  void fireWindow(String type) => _window[type]?.add(null);

  ({double width, double height}) screen = (width: 390, height: 844);
  @override
  ({double width, double height}) get screenSize {
    _maybeThrow();
    return screen;
  }

  bool fullscreenAllowed = true;
  @override
  bool get fullscreenEnabled {
    _maybeThrow();
    return fullscreenAllowed;
  }

  @override
  bool inFullscreen = false;
  final calls = <String>[];
  Object? fullscreenError, lockError;
  @override
  Future<void> requestFullscreen() async {
    calls.add('requestFullscreen');
    if (fullscreenError != null) throw fullscreenError!;
    inFullscreen = true;
  }

  @override
  void exitFullscreen() {
    _maybeThrow();
    calls.add('exitFullscreen');
    inFullscreen = false;
  }

  @override
  Future<void> lockLandscape() async {
    calls.add('lockLandscape');
    if (lockError != null) throw lockError!;
  }

  @override
  void unlockOrientation() => calls.add('unlockOrientation');

  final _document = <String, StreamController<void>>{};
  @override
  Stream<void> documentEvents(String type) => (_document[type] ??= StreamController<void>.broadcast()).stream;
  void fireDocument(String type) => _document[type]?.add(null);
  bool hasDocumentListener(String type) => _document[type]?.hasListener ?? false;

  Set<String> navigator = {'share', 'canShare'};
  @override
  bool navigatorHas(String name) => navigator.contains(name);

  bool canShareFiles = true;
  @override
  bool canShareFile(BrowserFile file, {required String title, required String text}) => canShareFiles;

  final shares = <({String title, String text, String? url, BrowserFile? file})>[];
  Object? shareError;
  @override
  Future<void> share({required String title, required String text, String? url, BrowserFile? file}) async {
    shares.add((title: title, text: text, url: url, file: file));
    if (shareError != null) throw shareError!;
  }

  final objectUrls = <String, ({Uint8List bytes, String mime})>{};
  final revoked = <String>[];
  final downloads = <({String url, String name})>[];
  Object? downloadError;
  @override
  String createObjectUrl(Uint8List bytes, String mime) {
    if (downloadError != null) throw downloadError!;
    final url = 'blob:${objectUrls.length}';
    objectUrls[url] = (bytes: bytes, mime: mime);
    return url;
  }

  @override
  void revokeObjectUrl(String url) => revoked.add(url);
  @override
  void clickDownload(String url, String name) => downloads.add((url: url, name: name));

  final frames = <String, List<FakePlayerFrame>>{};
  @override
  List<PlayerFrame> framesWithElement(String elementId) {
    _maybeThrow();
    return frames[elementId] ?? const [];
  }
}

/// A YouTube player frame in memory.
class FakePlayerFrame implements PlayerFrame {
  FakePlayerFrame({this.hasPlayer = true, Map<String, Object? Function(List<Object>)>? player, Set<String>? window})
    : player = player ?? {},
      window = window ?? {'stSetAd'};

  @override
  bool hasPlayer;
  final Map<String, Object? Function(List<Object>)> player;
  final Set<String> window;
  final calls = <(String, List<Object>)>[];
  final windowCalls = <(String, List<Object>)>[];
  final pointerEvents = <(String, String)>[];
  Object? error;

  @override
  bool playerHas(String method) => player.containsKey(method);

  @override
  Object? callPlayer(String method, List<Object> args, {String? field}) {
    if (error != null) throw error!;
    calls.add((method, args));
    final r = player[method]!(args);
    return field != null && r is Map ? r[field] : r;
  }

  @override
  bool windowHas(String name) {
    if (error != null) throw error!;
    return window.contains(name);
  }

  @override
  void callWindow(String name, List<Object> args) => windowCalls.add((name, args));

  @override
  void setPointerEvents(String elementId, String value) {
    if (error != null) throw error!;
    pointerEvents.add((elementId, value));
  }
}
