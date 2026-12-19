// The page adapter (lib/core/platform/browser_host_web.dart) in a real browser:
//   CHROME_EXECUTABLE=<chromium> flutter test --platform chrome test/web
// The VM run skips this file (@TestOn), where the logic around the adapter is
// tested against a fake page (test/platform/browser_logic_test.dart).
@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/core/platform/browser_fullscreen.dart';
import 'package:solo_tube/core/platform/browser_history.dart';
import 'package:solo_tube/core/platform/browser_host.dart';
import 'package:solo_tube/core/platform/online_events.dart';
import 'package:solo_tube/core/platform/web_files.dart';
import 'package:solo_tube/core/platform/web_url.dart';
import 'package:solo_tube/core/platform/yt_direct.dart';
import 'package:web/web.dart' as web;

void main() {
  final host = BrowserHost.instance!;

  test('the address: base, href, hash, and replacing it in place', () {
    final before = web.window.location.href;
    addTearDown(() => web.window.history.replaceState(null, '', before));
    expect(Uri.parse(host.baseUri).isScheme('http'), isTrue);
    expect(appBaseUri(), Uri.parse(web.document.baseURI));
    expect(host.locationHref, before);
    host.replaceUrl('/somewhere#/watch/abc');
    expect(host.locationHash, '#/watch/abc');
    redirectLegacyHashUrl();
    expect(Uri.parse(host.locationHref).path, endsWith('/watch/abc'));
  });

  test('history: a duplicate entry, Back, and a capturing popstate listener', () async {
    final length = web.window.history.length;
    host.pushDuplicateState();
    expect(web.window.history.length, length + 1);
    final popped = Completer<void>();
    final stop = host.listenPopState(() {
      popped.complete();
      return true; // handled: listeners added later never see it
    });
    var bubbled = 0;
    final f = ((web.Event _) => bubbled++).toJS;
    web.window.addEventListener('popstate', f);
    addTearDown(() => web.window.removeEventListener('popstate', f));
    host.historyBack();
    await popped.future.timeout(const Duration(seconds: 5));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(bubbled, 0);
    stop();
    final h = BrowserHistory.platform()!;
    expect(h.location, web.window.location.href);
  });

  test('network: navigator.onLine and window events', () async {
    expect(host.onLine, web.window.navigator.onLine);
    expect(browserOnline(), host.onLine);
    final seen = <bool>[];
    final sub = browserOnlineChanges()!.listen(seen.add);
    web.window.dispatchEvent(web.Event('offline'));
    web.window.dispatchEvent(web.Event('online'));
    await Future<void>.delayed(Duration.zero);
    expect(seen, [false, true]);
    await sub.cancel();
  });

  test('screen and fullscreen', () async {
    expect(host.screenSize.width, greaterThan(0));
    expect(host.screenSize.height, greaterThan(0));
    expect(host.fullscreenEnabled, isA<bool>());
    expect(host.inFullscreen, isFalse);
    // Without a tap the browser refuses fullscreen, and a desktop has no orientation lock.
    await expectLater(host.requestFullscreen(), throwsA(anything));
    await expectLater(host.lockLandscape(), throwsA(anything));
    host.unlockOrientation();
    requestBrowserFullscreen(); // refused quietly
    exitBrowserFullscreen(); // not in fullscreen: nothing to leave
    var changes = 0;
    final sub = host.documentEvents('fullscreenchange').listen((_) => changes++);
    web.document.dispatchEvent(web.Event('fullscreenchange'));
    await Future<void>.delayed(Duration.zero);
    expect(changes, 1);
    await sub.cancel();
  });

  test('navigator members, object URLs and a download link', () {
    expect(host.navigatorHas('onLine'), isTrue);
    expect(host.navigatorHas('noSuchMember'), isFalse);
    final bytes = Uint8List.fromList([137, 80, 78, 71]);
    final url = host.createObjectUrl(bytes, 'image/png');
    expect(url, startsWith('blob:'));
    final anchors = web.document.querySelectorAll('a').length;
    host.clickDownload(url, 'card.png');
    expect(web.document.querySelectorAll('a').length, anchors, reason: 'the link is removed after the click');
    host.revokeObjectUrl(url);
    expect(webDownload(bytes, name: 'card.png', mime: 'image/png'), isTrue);
  });

  test('sharing where the browser has the Web Share API', () async {
    final file = BrowserFile(bytes: Uint8List(4), name: 'a.png', mime: 'image/png');
    if (host.navigatorHas('canShare')) {
      expect(host.canShareFile(file, title: 't', text: 'x'), isA<bool>());
    }
    if (!host.navigatorHas('share')) {
      markTestSkipped('this browser has no navigator.share');
      return;
    }
    // Without a tap the browser refuses to open the sheet.
    await expectLater(host.share(title: 't', text: 'x', url: 'https://example.com', file: file), throwsA(anything));
  }, timeout: const Timeout(Duration(seconds: 20)));

  group('a YouTube player frame', () {
    late web.HTMLIFrameElement frame;
    setUp(() async {
      frame = web.HTMLIFrameElement()
        ..srcdoc = '''
<html><body><div id="youtube_a_b"></div><iframe></iframe><script>
window.player = {
  seekTo: function (t, ahead) { window.lastT = t; window.lastAhead = ahead; },
  getPlayerState: function () { return 1; },
  getCurrentTime: function () { return 12.5; },
  getDuration: function () { return 300; },
  getVideoData: function () { return {video_id: 'a-b'}; }
};
window.stSetAd = function (ad) { window.ad = ad; };
</script></body></html>'''.toJS;
      final loaded = frame.onLoad.first;
      web.document.body!.append(frame);
      await loaded;
      addTearDown(() => frame.remove());
    });

    JSObject win() => frame.contentWindow! as JSObject;

    test('found by the element id in its document', () {
      expect(host.framesWithElement('youtube_a_b'), hasLength(1));
      expect(host.framesWithElement('youtube_other'), isEmpty);
    });

    test('player calls, reads, window calls and pointer events', () {
      final f = host.framesWithElement('youtube_a_b').single;
      expect(f.hasPlayer, isTrue);
      expect(f.playerHas('seekTo'), isTrue);
      expect(f.playerHas('nope'), isFalse);
      f.callPlayer('seekTo', [12.5, true]);
      expect((win()['lastT'].dartify(), win()['lastAhead'].dartify()), (12.5, true));
      expect(f.callPlayer('getVideoData', const [], field: 'video_id'), 'a-b');
      expect(f.callPlayer('getPlayerState', const [], field: 'video_id'), 1, reason: 'a number has no fields');
      expect(f.windowHas('stSetAd'), isTrue);
      f.callWindow('stSetAd', [true]);
      expect(win()['ad'].dartify(), true);
      f.setPointerEvents('youtube_a_b', 'none');
      final doc = frame.contentDocument!;
      expect(frame.style.pointerEvents, 'none');
      expect((doc.getElementById('youtube_a_b')! as web.HTMLElement).style.pointerEvents, 'none');
      expect((doc.querySelector('iframe')! as web.HTMLElement).style.pointerEvents, 'none');
      expect(doc.body!.style.pointerEvents, 'none');
      expect((doc.documentElement! as web.HTMLElement).style.pointerEvents, 'none');
    });

    test('through yt_direct, end to end', () {
      expect(ytDirectCall('a-b', 'seekTo', [3, true]), isTrue);
      final r = ytDirectRead('a-b')!;
      expect((r.state, r.time, r.duration, r.videoId), (1, 12.5, 300.0, 'a-b'));
      ytSetInputLocked('a-b', false);
      expect(frame.style.pointerEvents, 'auto');
      ytSetAd('a-b', false);
      expect(win()['ad'].dartify(), false);
    });

    test('a frame without a player is not ready', () {
      win()['player'] = null;
      expect(host.framesWithElement('youtube_a_b').single.hasPlayer, isFalse);
      expect(ytDirectCall('a-b', 'seekTo', [1]), isFalse);
    });
  });
}
