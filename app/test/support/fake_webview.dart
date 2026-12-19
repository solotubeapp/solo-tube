import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

/// A web view that renders nothing, so screens hosting the YouTube player can be
/// pumped in widget tests. The player's iframe API talks to it like to a page:
/// [send] delivers a message from the "page" (a player state, a position).
class FakeWebViewPlatform extends WebViewPlatform {
  final controllers = <FakeWebViewController>[];

  /// Installs a fresh fake for one test.
  static FakeWebViewPlatform install() {
    final p = FakeWebViewPlatform();
    WebViewPlatform.instance = p;
    return p;
  }

  @override
  PlatformWebViewController createPlatformWebViewController(PlatformWebViewControllerCreationParams params) {
    final c = FakeWebViewController(params);
    controllers.add(c);
    return c;
  }

  @override
  PlatformNavigationDelegate createPlatformNavigationDelegate(PlatformNavigationDelegateCreationParams params) => _FakeNavigationDelegate(params);

  @override
  PlatformWebViewWidget createPlatformWebViewWidget(PlatformWebViewWidgetCreationParams params) => _FakeWebViewWidget(params);
}

class FakeWebViewController extends PlatformWebViewController {
  FakeWebViewController(super.params) : super.implementation();

  final channels = <String, void Function(JavaScriptMessage)>{};
  final scripts = <String>[];

  /// Delivers [data] from the player page to the app, as the iframe API does.
  void send(String playerId, Map<String, Object?> data) {
    for (final c in channels.values) {
      c(JavaScriptMessage(message: jsonEncode({'playerId': playerId, ...data})));
    }
  }

  @override
  Future<void> addJavaScriptChannel(JavaScriptChannelParams params) async => channels[params.name] = params.onMessageReceived;
  @override
  Future<void> removeJavaScriptChannel(String javaScriptChannelName) async => channels.remove(javaScriptChannelName);
  @override
  Future<void> runJavaScript(String javaScript) async => scripts.add(javaScript);
  @override
  Future<Object> runJavaScriptReturningResult(String javaScript) async {
    scripts.add(javaScript);
    // The player's ad probe (PlayerSession): what the player reports, if set.
    if (javaScript.contains('getPlayerState()')) return probe ?? '';
    if (javaScript.contains('getVideoData')) return '{"video_id": "", "author": "", "title": ""}';
    if (javaScript.contains('getDuration')) return duration;
    return 0;
  }

  /// What the player reports as the video's length.
  double duration = 300;

  /// The ad probe's answer: a JSON string ({"s": state, "t": time, "d": duration,
  /// "v": video id}), as Android's webview returns it; null: unreadable.
  String? probe;

  /// How many times the ad probe has read the player.
  int get probes => scripts.where((s) => s.contains('getPlayerState()')).length;

  /// Whether the player page has been loaded.
  bool loaded = false;

  @override
  Future<void> loadHtmlString(String html, {String? baseUrl}) async => loaded = true;

  @override
  Future<void> reload() async => scripts.add('reload()');
  @override
  Future<void> setJavaScriptMode(JavaScriptMode javaScriptMode) async {}
  @override
  Future<void> setPlatformNavigationDelegate(PlatformNavigationDelegate handler) async {}
  @override
  Future<void> setUserAgent(String? userAgent) async {}
  @override
  Future<void> enableZoom(bool enabled) async {}
  @override
  Future<void> setBackgroundColor(Color color) async {}
}

class _FakeNavigationDelegate extends PlatformNavigationDelegate {
  _FakeNavigationDelegate(super.params) : super.implementation();

  @override
  Future<void> setOnNavigationRequest(NavigationRequestCallback onNavigationRequest) async {}
  @override
  Future<void> setOnPageStarted(PageEventCallback onPageStarted) async {}
  @override
  Future<void> setOnPageFinished(PageEventCallback onPageFinished) async {}
  @override
  Future<void> setOnProgress(ProgressCallback onProgress) async {}
  @override
  Future<void> setOnWebResourceError(WebResourceErrorCallback onWebResourceError) async {}
  @override
  Future<void> setOnUrlChange(UrlChangeCallback onUrlChange) async {}
  @override
  Future<void> setOnHttpAuthRequest(HttpAuthRequestCallback onHttpAuthRequest) async {}
  @override
  Future<void> setOnHttpError(HttpResponseErrorCallback onHttpError) async {}
  @override
  Future<void> setOnSSlAuthError(SslAuthErrorCallback onSslAuthError) async {}
}

class _FakeWebViewWidget extends PlatformWebViewWidget {
  _FakeWebViewWidget(super.params) : super.implementation();

  @override
  Widget build(BuildContext context) => const ColoredBox(color: Color(0xFF000000));
}
