// The browser-facing logic (web_url, web_share, web_files, online_events,
// screen_size, browser_fullscreen, browser_history, yt_direct) on the Dart VM,
// against a fake page. The real page adapter is tested in a browser:
// test/web/browser_host_web_test.dart.

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/core/platform/app_platform.dart';
import 'package:solo_tube/core/platform/browser_fullscreen.dart';
import 'package:solo_tube/core/platform/browser_history.dart';
import 'package:solo_tube/core/platform/browser_host.dart';
import 'package:solo_tube/core/platform/browser_host_stub.dart';
import 'package:solo_tube/core/platform/online_events.dart';
import 'package:solo_tube/core/platform/screen_size.dart';
import 'package:solo_tube/core/platform/web_files.dart';
import 'package:solo_tube/core/platform/web_share.dart';
import 'package:solo_tube/core/platform/web_url.dart';
import 'package:solo_tube/core/platform/yt_direct.dart';

import '../support/fake_browser.dart';

void main() {
  test('off the web there is no page, and AppPlatform follows the build', () {
    expect(pageBrowserHost(), isNull);
    expect(BrowserHost.instance, isNull);
    AppPlatform.isWeb = true;
    AppPlatform.reset();
    expect(AppPlatform.isWeb, kIsWeb);
  });

  group('off the web every call is a no-op', () {
    test('address, share, files, network, fullscreen, history, player', () async {
      expect(appBaseUri(), isNull);
      redirectLegacyHashUrl(); // nothing to do
      expect(await webShare(title: 't', text: 'x', url: 'u'), isFalse);
      expect(await webShareFile(bytes: Uint8List(1), name: 'a.png', mime: 'image/png', title: 't', text: 'x'), isFalse);
      expect(webDownload(Uint8List(1), name: 'a.png', mime: 'image/png'), isFalse);
      expect(browserOnline(), isNull);
      expect(browserOnlineChanges(), isNull);
      requestBrowserFullscreen();
      exitBrowserFullscreen();
      expect(browserFullscreenSupported(), isFalse);
      onBrowserFullscreenExit(() => fail('no browser'))();
      expect(BrowserHistory.platform(), isNull);
      expect(ytDirectCall('abc', 'seekTo', [1]), isFalse);
      expect(ytDirectRead('abc'), isNull);
      ytLockInput('abc');
      ytSetAd('abc', true);
    });
  });

  group('address', () {
    test('the base comes from the document; an unparsable base is none', () {
      final host = useWeb(host: FakeBrowserHost(baseUri: 'https://app.test/sub/'))!;
      expect(appBaseUri(), Uri.parse('https://app.test/sub/'));
      host.baseUri = 'http://[bad';
      expect(appBaseUri(), isNull);
      host.locationHash = '#/watch/abc';
      redirectLegacyHashUrl();
      expect(host.replaced, isEmpty, reason: 'no base to resolve against');
    });

    test('an old hash link is rewritten in place to its path', () {
      final host = useWeb(host: FakeBrowserHost(baseUri: 'https://app.test/', locationHash: '#/watch/abc?t=12'))!;
      redirectLegacyHashUrl();
      expect(host.replaced, ['https://app.test/watch/abc?t=12']);
    });

    test('a plain address or an in-page anchor stays', () {
      final host = useWeb(host: FakeBrowserHost(locationHash: '#top'))!;
      redirectLegacyHashUrl();
      host.locationHash = '';
      redirectLegacyHashUrl();
      expect(host.replaced, isEmpty);
    });
  });

  group('share sheet', () {
    test('shares title, text and the link; no link is left out', () async {
      final host = useWeb(host: FakeBrowserHost())!;
      expect(await webShare(title: 'T', text: 'X', url: 'https://l'), isTrue);
      expect(await webShare(title: 'T', text: 'X', url: ''), isTrue);
      expect(host.shares.map((s) => s.url), ['https://l', null]);
      expect(host.shares.first.title, 'T');
      expect(host.shares.first.text, 'X');
    });

    test('no Web Share API: the caller copies instead', () async {
      final host = useWeb(host: FakeBrowserHost()..navigator = {})!;
      expect(await webShare(title: 'T', text: 'X', url: 'u'), isFalse);
      expect(host.shares, isEmpty);
    });

    test('a closed sheet counts as shared; another failure does not', () async {
      final host = useWeb(host: FakeBrowserHost())!;
      host.shareError = 'AbortError: Share canceled';
      expect(await webShare(title: 'T', text: 'X', url: 'u'), isTrue);
      host.shareError = 'NotAllowedError';
      expect(await webShare(title: 'T', text: 'X', url: 'u'), isFalse);
      expect(isShareAbort(StateError('AbortError')), isTrue);
      expect(isShareAbort(StateError('TypeError')), isFalse);
    });
  });

  group('files', () {
    final png = Uint8List.fromList([1, 2, 3]);

    test('a file is shared with its name, type, title and text', () async {
      final host = useWeb(host: FakeBrowserHost())!;
      expect(await webShareFile(bytes: png, name: 'card.png', mime: 'image/png', title: 'T', text: 'X'), isTrue);
      final s = host.shares.single;
      expect((s.title, s.text, s.url), ('T', 'X', null));
      expect((s.file!.name, s.file!.mime, s.file!.bytes), ('card.png', 'image/png', png));
    });

    test('a browser without canShare, or that cannot share files, falls back', () async {
      final host = useWeb(host: FakeBrowserHost()..navigator = {'share'})!;
      expect(await webShareFile(bytes: png, name: 'a', mime: 'image/png', title: 'T', text: 'X'), isFalse);
      host
        ..navigator = {'share', 'canShare'}
        ..canShareFiles = false;
      expect(await webShareFile(bytes: png, name: 'a', mime: 'image/png', title: 'T', text: 'X'), isFalse);
      expect(host.shares, isEmpty);
    });

    test('a closed sheet counts as shared; another failure does not', () async {
      final host = useWeb(host: FakeBrowserHost())!..shareError = 'AbortError';
      expect(await webShareFile(bytes: png, name: 'a', mime: 'image/png', title: 'T', text: 'X'), isTrue);
      host.shareError = 'DataError';
      expect(await webShareFile(bytes: png, name: 'a', mime: 'image/png', title: 'T', text: 'X'), isFalse);
    });

    test('a download clicks a link to the file and releases it a minute later', () {
      fakeAsync((async) {
        final host = useWeb(host: FakeBrowserHost())!;
        expect(webDownload(png, name: 'card.png', mime: 'image/png'), isTrue);
        final d = host.downloads.single;
        expect(d.name, 'card.png');
        expect(host.objectUrls[d.url]!.bytes, png);
        expect(host.objectUrls[d.url]!.mime, 'image/png');
        async.elapse(downloadUrlLife - const Duration(seconds: 1));
        expect(host.revoked, isEmpty, reason: 'the download may still be reading it');
        async.elapse(const Duration(seconds: 1));
        expect(host.revoked, [d.url]);
      });
    });

    test('a refused download is reported', () {
      final host = useWeb(host: FakeBrowserHost())!..downloadError = StateError('blocked');
      expect(webDownload(png, name: 'a', mime: 'image/png'), isFalse);
      expect(host.downloads, isEmpty);
    });
  });

  group('network', () {
    test('navigator.onLine and the online/offline events, until cancelled', () async {
      final host = useWeb(host: FakeBrowserHost())!;
      expect(browserOnline(), isTrue);
      host.onLine = false;
      expect(browserOnline(), isFalse);
      final seen = <bool>[];
      final sub = browserOnlineChanges()!.listen(seen.add);
      host.fireWindow('offline');
      host.fireWindow('online');
      await pumpEventQueue();
      expect(seen, [false, true]);
      await sub.cancel();
      host.fireWindow('offline');
      await pumpEventQueue();
      expect(seen, [false, true], reason: 'no listener after cancel');
    });
  });

  group('screen size', () {
    double? side;
    Widget probe() => Builder(
      key: UniqueKey(),
      builder: (context) {
        side = screenShortestSide(context);
        return const SizedBox();
      },
    );

    testWidgets('the web asks the browser for its screen, not the window', (t) async {
      final host = useWeb(host: FakeBrowserHost())!..screen = (width: 1180, height: 820);
      await t.pumpWidget(probe());
      expect(side, 820);
      host.screen = (width: 0, height: 820);
      await t.pumpWidget(probe());
      expect(side, isNull, reason: 'a browser that says 0 does not know');
      host.throwOnAll = StateError('no screen');
      await t.pumpWidget(probe());
      expect(side, isNull);
    });
  });

  group('browser fullscreen', () {
    test('asks for fullscreen, then landscape', () async {
      final host = useWeb(host: FakeBrowserHost())!;
      requestBrowserFullscreen();
      expect(host.calls, ['requestFullscreen'], reason: 'asked at once, inside the tap');
      await pumpEventQueue();
      expect(host.calls, ['requestFullscreen', 'lockLandscape']);
      expect(host.inFullscreen, isTrue);
    });

    test('a refused fullscreen asks for no landscape; a refused lock is quiet', () async {
      final host = useWeb(host: FakeBrowserHost())!..fullscreenError = StateError('no gesture');
      requestBrowserFullscreen();
      await pumpEventQueue();
      expect(host.calls, ['requestFullscreen']);
      host
        ..fullscreenError = null
        ..lockError = StateError('desktop');
      requestBrowserFullscreen();
      await pumpEventQueue();
      expect(host.calls, ['requestFullscreen', 'requestFullscreen', 'lockLandscape']);
    });

    test('leaves fullscreen only when in it, unlocking the orientation first', () {
      final host = useWeb(host: FakeBrowserHost())!;
      exitBrowserFullscreen();
      expect(host.calls, isEmpty);
      host.inFullscreen = true;
      exitBrowserFullscreen();
      expect(host.calls, ['unlockOrientation', 'exitFullscreen']);
      host
        ..inFullscreen = true
        ..throwOnAll = StateError('gone');
      exitBrowserFullscreen(); // never throws
    });

    test('supported where the browser says so; never throws', () {
      final host = useWeb(host: FakeBrowserHost())!;
      expect(browserFullscreenSupported(), isTrue);
      host.fullscreenAllowed = false;
      expect(browserFullscreenSupported(), isFalse);
      host.throwOnAll = StateError('x');
      expect(browserFullscreenSupported(), isFalse);
    });

    test('the exit listener fires on leaving fullscreen only, until stopped', () async {
      final host = useWeb(host: FakeBrowserHost())!;
      var exits = 0;
      final stop = onBrowserFullscreenExit(() => exits++);
      host.inFullscreen = true;
      host.fireDocument('fullscreenchange'); // entering
      await pumpEventQueue();
      expect(exits, 0);
      host.inFullscreen = false;
      host.fireDocument('fullscreenchange'); // the browser left by itself
      await pumpEventQueue();
      expect(exits, 1);
      host.fireDocument('fullscreenchange'); // still out
      await pumpEventQueue();
      expect(exits, 1);
      stop();
      expect(host.hasDocumentListener('fullscreenchange'), isFalse);
    });
  });

  group('history', () {
    test('one history per page, on the page host', () {
      final host = useWeb(host: FakeBrowserHost(locationHref: 'https://app.test/words'))!;
      final h = BrowserHistory.platform()!;
      expect(BrowserHistory.platform(), same(h));
      expect(h.location, 'https://app.test/words');
      h.pushDuplicate();
      h.back();
      expect((host.pushes, host.backs), (1, 1));
    });

    test('one popstate listener at a time; unlisten stops it', () {
      final host = useWeb(host: FakeBrowserHost())!;
      final h = HostHistory(host);
      var a = 0, b = 0;
      h.listen(() {
        a++;
        return false;
      });
      h.listen(() {
        b++;
        return true;
      });
      expect(host.popListeners, hasLength(1));
      expect(host.pop(), isTrue);
      expect((a, b), (0, 1));
      h.unlisten();
      h.unlisten();
      expect(host.popListeners, isEmpty);
    });
  });

  group('YouTube player frame', () {
    late FakeBrowserHost host;
    late FakePlayerFrame frame;
    setUp(() {
      host = useWeb(host: FakeBrowserHost())!;
      frame = FakePlayerFrame(
        player: {
          'seekTo': (_) => null,
          'getPlayerState': (_) => 1,
          'getCurrentTime': (_) => 12.5,
          'getDuration': (_) => 300,
          'getVideoData': (_) => {'video_id': 'a-b'},
        },
      );
      host.frames['youtube_a_b'] = [frame];
    });

    test("the element id turns the key's dashes into underscores", () {
      expect(ytElementId('a-b-c'), 'youtube_a_b_c');
    });

    test('calls the player with every argument', () {
      expect(ytDirectCall('a-b', 'seekTo', [12.5, true]), isTrue);
      expect(frame.calls.single.$1, 'seekTo');
      expect(frame.calls.single.$2, [12.5, true]);
    });

    test('not ready: no frame, no player, no such method, or the call throws', () {
      expect(ytDirectCall('other', 'seekTo', [1]), isFalse);
      expect(ytDirectCall('a-b', 'unloadModule', ['cc']), isFalse);
      frame.error = StateError('boom');
      expect(ytDirectCall('a-b', 'seekTo', [1]), isFalse);
      frame
        ..error = null
        ..hasPlayer = false;
      expect(ytDirectCall('a-b', 'seekTo', [1]), isFalse);
      host.throwOnAll = StateError('page');
      expect(ytDirectCall('a-b', 'seekTo', [1]), isFalse);
    });

    test('reads state, time, duration and video id', () {
      final r = ytDirectRead('a-b')!;
      expect((r.state, r.time, r.duration, r.videoId), (1, 12.5, 300.0, 'a-b'));
    });

    test('a half-ready player reads as unknown, 0 and no id', () {
      frame.player
        ..remove('getPlayerState')
        ..['getCurrentTime'] = ((_) => 'x')
        ..['getVideoData'] = ((_) => {'video_id': 7});
      final r = ytDirectRead('a-b')!;
      expect((r.state, r.time, r.duration, r.videoId), (-2, 0.0, 300.0, ''));
      frame.player['getVideoData'] = (_) => null;
      expect(ytDirectRead('a-b')!.videoId, '');
      frame.player.remove('getVideoData');
      expect(ytDirectRead('a-b')!.videoId, '');
    });

    test('a read that throws, or no player, is null', () {
      frame.error = StateError('x');
      expect(ytDirectRead('a-b'), isNull);
      frame
        ..error = null
        ..hasPlayer = false;
      expect(ytDirectRead('a-b'), isNull);
    });

    test('input lock and ad state reach every frame of the player', () {
      final second = FakePlayerFrame(window: {});
      host.frames['youtube_a_b'] = [frame, second];
      ytLockInput('a-b');
      ytSetInputLocked('a-b', false);
      expect(frame.pointerEvents, [('youtube_a_b', 'none'), ('youtube_a_b', 'auto')]);
      expect(second.pointerEvents, hasLength(2));
      ytSetAd('a-b', true);
      expect(frame.windowCalls.single.$1, 'stSetAd');
      expect(frame.windowCalls.single.$2, [true]);
      expect(second.windowCalls, isEmpty, reason: 'a page without stSetAd');
    });

    test('a frame that throws does not stop the others', () {
      final good = FakePlayerFrame();
      frame.error = StateError('x');
      host.frames['youtube_a_b'] = [frame, good];
      ytSetInputLocked('a-b', true);
      ytSetAd('a-b', false);
      expect(good.pointerEvents.single.$2, 'none');
      expect(good.windowCalls.single.$2, [false]);
    });
  });
}
