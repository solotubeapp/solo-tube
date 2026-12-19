// Runs the screen walkthrough (screens_test.dart) on the Dart VM, with a fake web
// view standing in for YouTube: the CI lanes' logic without a simulator or an
// emulator. Not run by CI. Serve the static data first (deploy/web-preview/data),
// then:
//   flutter test -d flutter-tester integration_test/vm_walkthrough_harness_test.dart \
//     --dart-define=DATA_SOURCE=static --dart-define=STATIC_BASE=http://127.0.0.1:<port>/data \
//     --dart-define=YT=refuse|play|stuck [--dart-define=SIZE=1376x1032]
// Screenshots can't be taken on the VM: their failures are expected.
//   --dart-define=YT=refuse : the video cues, playVideo answers error 150 (CI's bot check)
//   --dart-define=YT=play   : the video cues and plays
//   --dart-define=YT=stuck  : YouTube's player never loads
import 'dart:async';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';

import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import '../test/support/fake_webview.dart';
import 'screens_test.dart' as walkthrough;

const _mode = String.fromEnvironment('YT', defaultValue: 'refuse');


class _Ctl extends FakeWebViewController {
  _Ctl(super.params);
  String html = '';
  @override
  Future<void> loadHtmlString(String html, {String? baseUrl}) async {
    this.html = html;
    await super.loadHtmlString(html, baseUrl: baseUrl);
  }
}

class _Platform extends FakeWebViewPlatform {
  @override
  PlatformWebViewController createPlatformWebViewController(PlatformWebViewControllerCreationParams params) {
    final c = _Ctl(params);
    controllers.add(c);
    return c;
  }
}

void main() {
  // A Pixel 7 (412x915 logical), or --dart-define=SIZE=WxH (logical, dpr 2).
  final view = TestWidgetsFlutterBinding.instance.platformDispatcher.implicitView!;
  const size = String.fromEnvironment('SIZE');
  if (size.isEmpty) {
    view.devicePixelRatio = 2.625;
    view.physicalSize = const Size(1081.5, 2401.875);
  } else {
    final wh = size.split('x').map(double.parse).toList();
    view.devicePixelRatio = 2;
    view.physicalSize = Size(wh[0] * 2, wh[1] * 2);
  }

  final platform = _Platform();
  WebViewPlatform.instance = platform;
  final seen = <FakeWebViewController, int>{};
  final readySent = <FakeWebViewController>{};
  final cued = <FakeWebViewController>{};
  final playing = <FakeWebViewController, double>{};
  final idRe = RegExp(r"['\x22]([A-Za-z0-9_-]{11})['\x22]");
  Timer.periodic(const Duration(milliseconds: 150), (_) {
    for (final c in platform.controllers) {
      if (!c.loaded) continue;
      String? id;
      for (final s in c.scripts) {
        if (s.contains('cueVideoById') || s.contains('loadVideoById')) id = idRe.firstMatch(s)?.group(1) ?? id;
      }
      final pids = RegExp(r'youtube_[A-Za-z0-9_]+').allMatches((c as _Ctl).html).map((m) => m.group(0)!).toSet();
      void send(Map<String, Object?> m) {
        for (final p in pids) {
          c.send(p, m);
        }
      }
      if (_mode == 'stuck') continue; // YouTube's player never loads
      if (!readySent.contains(c)) {
        readySent.add(c);
        send({'Ready': true});
      }
      if (id == null) continue;
      if (!cued.contains(c)) {
        cued.add(c);
        send({'StateChange': 5});
      }
      final n = c.scripts.length;
      final from = seen[c] ?? 0;
      seen[c] = n;
      for (final s in c.scripts.sublist(from)) {
        if (s.contains('playVideo(')) {
          if (_mode == 'refuse') {
            send({'PlayerError': 150});
          } else {
            playing[c] = playing[c] ?? 0;
            send({'StateChange': 1});
          }
        } else if (s.contains('pauseVideo(')) {
          playing.remove(c);
          send({'StateChange': 2});
        }
      }
      if (playing.containsKey(c)) {
        playing[c] = playing[c]! + 0.15;
        send({'VideoState': '{"currentTime": ${playing[c]}, "loadedFraction": 0.5}'});
      }
    }
  });
  walkthrough.main();
}
