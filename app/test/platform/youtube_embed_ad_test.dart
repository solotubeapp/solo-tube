// IframeYoutubeEmbed's ad side (reading the player, its ad state) in the app's
// webview and on the web (the player's frame), a command that fails for another
// reason than a timeout, and the web's check for a reloaded page's player.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/core/platform/youtube_embed.dart';
import 'package:solo_tube/core/platform/yt_direct.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../support/fake_browser.dart';
import '../support/fake_webview.dart';
import 'youtube_embed_test.dart' show RawPlayer;

void main() {
  late FakeWebViewPlatform platform;
  setUp(() {
    platform = FakeWebViewPlatform.install();
    rootBundle.evict(playerHtmlAsset);
  });

  group('in the app (webview)', () {
    test('reads the player through one script; an unreadable page is nothing', () async {
      final e = IframeYoutubeEmbed(key: 'clip-1');
      final page = platform.controllers.isEmpty ? null : platform.controllers.first;
      // The controller's webview is created with its view; drive the fake directly.
      final c = page ?? (e.controller.webViewController.platform as FakeWebViewController);
      c.probe = jsonEncode({'s': 1, 't': 2.5, 'd': 30, 'v': 'ad000000001'});
      final s = (await e.readPlayer(const Duration(seconds: 3)))!;
      expect((s.state, s.time, s.duration, s.videoId), (PlayerState.playing, 2.5, 30.0, 'ad000000001'));
      c.probe = 'not json';
      expect(await e.readPlayer(const Duration(seconds: 4)), isNull);
      await e.close();
      expect(await e.readPlayer(const Duration(seconds: 5)), isNull, reason: 'closed');
    });

    test('an ad lifts the input lock and tells the page; its end puts both back', () async {
      final e = IframeYoutubeEmbed(key: 'clip-2');
      final c = e.controller.webViewController.platform as FakeWebViewController;
      e.setAd(true);
      e.setAd(false);
      await pumpEventQueue();
      final scripts = c.scripts.where((s) => s.contains('pointerEvents')).toList();
      expect(scripts, hasLength(2));
      expect(scripts.first, contains("pointerEvents='auto'"));
      expect(scripts.last, contains("pointerEvents='none'"));
      await e.close();
      e.setAd(true);
      expect(c.scripts.where((s) => s.contains('pointerEvents')), hasLength(2), reason: 'closed: nothing sent');
    });
  });

  group('on the web (the player\'s frame)', () {
    late FakeBrowserHost host;
    late FakePlayerFrame frame;
    setUp(() {
      host = useWeb(host: FakeBrowserHost())!;
      frame = FakePlayerFrame(
        player: {
          'getPlayerState': (_) => 3,
          'getCurrentTime': (_) => 7.0,
          'getDuration': (_) => 120.0,
          'getVideoData': (_) => {'video_id': 'abc'},
        },
      );
      host.frames[ytElementId('clip-w')] = [frame];
    });

    test('reads the player directly; no player is nothing', () async {
      final e = IframeYoutubeEmbed(key: 'clip-w');
      final s = (await e.readPlayer(Duration.zero))!;
      expect((s.state, s.time, s.duration, s.videoId), (PlayerState.buffering, 7.0, 120.0, 'abc'));
      frame.hasPlayer = false;
      expect(await e.readPlayer(Duration.zero), isNull);
      await e.close();
    });

    test('an ad unlocks the frame and tells its page', () async {
      final e = IframeYoutubeEmbed(key: 'clip-w');
      e.setAd(true);
      expect(frame.pointerEvents.last.$2, 'auto');
      expect(frame.windowCalls.last.$2, [true]);
      e.setAd(false);
      expect(frame.pointerEvents.last.$2, 'none');
      expect(frame.windowCalls.last.$2, [false]);
      await e.close();
    });

    testWidgets('a reloaded page is ready once its player has a state', (t) async {
      frame.player['getPlayerState'] = (_) => -2; // the API is not there yet
      final e = IframeYoutubeEmbed(key: 'clip-w', playerView: () => const SizedBox());
      var reloads = 0;
      e.reloads.listen((_) => reloads++);
      Widget host(bool wide) => MaterialApp(home: wide ? Row(children: [SizedBox(width: 300, child: e.view())]) : Column(children: [SizedBox(width: 300, child: e.view())]));
      await t.pumpWidget(host(false));
      await t.pumpWidget(host(true)); // built anew elsewhere: the page reloads
      for (var i = 0; i < 4; i++) {
        await t.pump(IframeYoutubeEmbed.reloadPoll);
      }
      expect(reloads, 0);
      frame.player['getPlayerState'] = (_) => 5;
      for (var i = 0; i < 4; i++) {
        await t.pump(IframeYoutubeEmbed.reloadPoll);
      }
      expect(reloads, 1);
      for (final c in platform.controllers) {
        c.send(ytElementId('clip-w'), {'Ready': true}); // closing doesn't wait for the API
      }
      await t.pumpWidget(const SizedBox());
      unawaited(e.close());
      await t.pump();
    });
  });

  test('a command that fails for another reason is dropped quietly', () async {
    final p = _Failing()..ready = true;
    await p.play(); // never throws at the caller
    expect(p.cueLost, isFalse);
  });
}

class _Failing extends RawPlayer {
  @override
  Future<void> rawPlay() async => throw StateError('the webview is gone');
}
