import 'dart:async';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/core/platform/youtube_embed.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../support/fake_webview.dart';

/// The native embed on a fake web view: each command reaches the player page.
void main() {
  late FakeWebViewPlatform platform;
  setUp(() {
    platform = FakeWebViewPlatform.install();
    rootBundle.evict(playerHtmlAsset);
  });

  Future<(IframeYoutubeEmbed, FakeWebViewController)> open(WidgetTester t, String key) async {
    final embed = IframeYoutubeEmbed(key: key);
    await t.pumpWidget(MaterialApp(home: SizedBox(width: 320, child: embed.view())));
    final page = platform.controllers.single;
    // The page itself loads for real (an asset).
    for (var i = 0; i < 50 && !page.loaded; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await t.pump();
    }
    page.send('youtube_$key', {'Ready': true});
    await t.pump();
    return (embed, page);
  }

  Future<void> closeEmbed(WidgetTester t, IframeYoutubeEmbed embed) async {
    await t.pumpWidget(const SizedBox());
    unawaited(embed.close());
    await t.pump(const Duration(seconds: 31));
  }

  testWidgets('cue, load, play, pause, seek and speed reach the player', (t) async {
    final (embed, page) = await open(t, 'cmds');
    Future<String> after(Future<void> Function() f) async {
      final n = page.scripts.length;
      var done = false;
      f().then((_) => done = true);
      for (var i = 0; i < 10 && !done; i++) {
        await t.pump(const Duration(milliseconds: 10));
      }
      expect(done, isTrue);
      return page.scripts.skip(n).join('\n');
    }

    expect(await after(() => embed.cue('abcdefghijk', startSeconds: 12)), allOf(contains('cueVideoById'), contains('abcdefghijk')));
    expect(await after(() => embed.load('abcdefghijk')), contains('loadVideoById'));
    expect(await after(embed.play), contains('playVideo'));
    expect(await after(embed.pause), contains('pauseVideo'));
    expect(await after(() => embed.seekTo(30)), contains('seekTo'));
    expect(await after(() => embed.setRate(0.75)), contains('setPlaybackRate'));
    expect(embed.cueLost, isFalse);
    await closeEmbed(t, embed);
  });

  testWidgets('captions are hidden now and twice more as YouTube loads them; none after close', (t) async {
    final (embed, page) = await open(t, 'captions');
    int unloads() => page.scripts.where((s) => s.contains('unloadModule("captions")')).length;
    embed.hideCaptions();
    await t.pump();
    expect(unloads(), 1);
    await t.pump(const Duration(milliseconds: 1500));
    expect(unloads(), 2);
    await t.pump(const Duration(seconds: 3));
    expect(unloads(), 3);
    embed.hideCaptions();
    await closeEmbed(t, embed);
    final at = unloads();
    await t.pump(const Duration(seconds: 5));
    expect(unloads(), at, reason: 'the pending ones were cancelled');
    embed.hideCaptions();
    expect(unloads(), at);
  });

  testWidgets('state changes and positions come through', (t) async {
    final (embed, page) = await open(t, 'values');
    final states = <PlayerState>[];
    final positions = <double>[];
    final s1 = embed.values.listen((v) => states.add(v.playerState));
    final s2 = embed.positions.listen(positions.add);
    page.send('youtube_values', {'StateChange': 1});
    page.send('youtube_values', {'StateChange': 1});
    page.send('youtube_values', {'VideoState': '{"currentTime": 12.5, "loadedFraction": 0.5}'});
    await t.pump();
    expect(states, contains(PlayerState.playing));
    expect(positions, [12.5]);
    unawaited(s1.cancel());
    unawaited(s2.cancel());
    await closeEmbed(t, embed);
  });

  testWidgets('a reloaded page: the real readiness check asks the page for its player', (t) async {
    final embed = IframeYoutubeEmbed(key: 'reload');
    final reloads = <void>[];
    embed.reloads.listen(reloads.add);
    await t.pumpWidget(MaterialApp(home: Column(children: [SizedBox(width: 320, child: embed.view())])));
    platform.controllers.last.send('youtube_reload', {'Ready': true});
    await t.pumpWidget(MaterialApp(home: Row(children: [SizedBox(width: 320, child: embed.view())])));
    for (var i = 0; i < 4; i++) {
      await t.pump(IframeYoutubeEmbed.reloadPoll);
    }
    final checks = platform.controllers.expand((c) => c.scripts).where((s) => s.contains('typeof player')).length;
    expect(checks, greaterThan(0));
    expect(reloads, isEmpty, reason: 'the fake page never reports a player (answers 0)');
    await closeEmbed(t, embed);
  });
}
