import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/core/platform/youtube_embed.dart';
import 'package:solo_tube/features/player/ad_detector.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

/// Records what reaches the player: direct calls (web), bridge seeks and bridge
/// scripts. [reachable] says whether the web player can be called directly.
class Recorder {
  Recorder({this.reachable = true});
  bool reachable;
  bool bridgeThrows = false;
  final direct = <String>[];
  final bridge = <String>[];
  final locked = <String>[];

  YtCommands commands({required bool web}) => YtCommands(
    key: 'clip-a1-b2',
    web: web,
    bridgeSeek: (t) async {
      if (bridgeThrows) throw StateError('closed');
      bridge.add('seekTo($t, allowSeekAhead)');
    },
    bridgeRun: (js) async {
      if (bridgeThrows) throw StateError('closed');
      bridge.add(js);
    },
    directCall: (key, method, args) {
      if (!reachable) return false;
      direct.add('$key $method ${args.join(',')}');
      return true;
    },
    lockInput: locked.add,
  );
}

/// The resilient commands over a raw player that can be "not ready" (the plugin
/// then throws TimeoutException after 30 s).
class RawPlayer with ResilientEmbedCommands {
  final sent = <String>[];
  bool ready = false;
  bool closed = false;

  Future<void> _send(String c) async {
    if (!ready) throw TimeoutException('YouTube player failed to initialize within 30 seconds.');
    sent.add(c);
  }

  @override
  Future<void> rawCue(String videoId, double? startSeconds) => _send('cue $videoId $startSeconds');
  @override
  Future<void> rawLoad(String videoId, double? startSeconds) => _send('load $videoId $startSeconds');
  @override
  Future<void> rawPlay() => _send('play');
  @override
  Future<void> rawPause() => _send('pause');
  @override
  Future<void> rawSeek(double seconds) => _send('seek $seconds');
  @override
  Future<void> rawRate(double rate) => _send('rate $rate');
  @override
  bool get isClosed => closed;

  @override
  Stream<YoutubePlayerValue> get values => const Stream.empty();
  @override
  Stream<double> get positions => const Stream.empty();
  @override
  Stream<void> get reloads => const Stream.empty();
  @override
  void hideCaptions() {}
  @override
  Widget view() => const SizedBox();
  @override
  Future<void> close() async => closed = true;
  @override
  Future<AdSample?> readPlayer(Duration at) async => null;
  @override
  void setAd(bool ad) {}
}

void main() {
  group('player page precache (offline: no uncaught error later)', () {
    test('loads the package page through the caching bundle once', () async {
      final b = _CountingBundle();
      await precachePlayerHtml(b);
      expect(b.keys, [playerHtmlAsset]);
      expect(await b.loadString(playerHtmlAsset), '<html></html>', reason: 'served from the cache');
      expect(b.loads, 1);
    });

    test('a failed load (offline at start) is swallowed', () async {
      await precachePlayerHtml(_CountingBundle(fail: true));
    });
  });

  group('resilient commands', () {
    test('a cue that timed out (frame not on screen yet) is sent again as a load on play', () async {
      final p = RawPlayer();
      await expectLater(p.cue('vid1', startSeconds: 12), completes, reason: 'never throws at the caller');
      expect(p.cueLost, isTrue);
      p.ready = true; // the clip is on screen now
      await p.play();
      expect(p.sent, ['load vid1 12.0']);
      expect(p.cueLost, isFalse);
      await p.play();
      expect(p.sent.last, 'play');
    });

    test('a seek while the cue is lost moves where the video loads', () async {
      final p = RawPlayer();
      await p.cue('vid1', startSeconds: 12);
      await p.seekTo(30);
      p.ready = true;
      await p.play();
      expect(p.sent, ['load vid1 30.0']);
    });

    test('a ready player gets the commands as they are; a closed one gets none', () async {
      final p = RawPlayer()..ready = true;
      await p.cue('vid1', startSeconds: 5);
      await p.play();
      await p.seekTo(9);
      await p.setRate(0.75);
      await p.pause();
      expect(p.sent, ['cue vid1 5.0', 'play', 'seek 9.0', 'rate 0.75', 'pause']);
      await p.close();
      await p.play();
      expect(p.sent.length, 5);
    });

    test('other command failures do not reach the caller either', () async {
      final p = RawPlayer();
      await expectLater(p.pause(), completes);
      await expectLater(p.setRate(1), completes);
      expect(p.cueLost, isFalse, reason: 'only a lost cue or load is replayed');
    });
  });

  group('web', () {
    test('seeks call the player directly with allowSeekAhead (the bridge would drop a two-argument call)', () async {
      final r = Recorder();
      await r.commands(web: true).seekTo(12.5);
      expect(r.direct, ['clip-a1-b2 seekTo 12.5,true']);
      expect(r.bridge, isEmpty);
    });

    test('a player not reachable yet gets the one-argument seek the bridge can parse', () async {
      final r = Recorder(reachable: false);
      await r.commands(web: true).seekTo(12.5);
      expect(r.bridge, ['player.seekTo(12.5)']);
    });

    test('captions are unloaded with direct calls, else one bridge call per module', () async {
      final r = Recorder();
      await r.commands(web: true).hideCaptions();
      expect(r.direct, ['clip-a1-b2 unloadModule captions', 'clip-a1-b2 unloadModule cc']);
      expect(r.bridge, isEmpty);

      final r2 = Recorder(reachable: false);
      await r2.commands(web: true).hideCaptions();
      expect(r2.bridge, ['player.unloadModule("captions")', 'player.unloadModule("cc")']);
      for (final js in r2.bridge) {
        expect(RegExp(r'^player\.(\w+)\(([\s\S]*)\);?$').hasMatch(js), isTrue, reason: 'the player page only runs player.method(arg) calls');
      }
    });

    test('input is locked on the web', () {
      final r = Recorder();
      r.commands(web: true).lockInput();
      expect(r.locked, ['clip-a1-b2']);
    });

    test('a bridge that is gone does not throw', () async {
      final r = Recorder(reachable: false)..bridgeThrows = true;
      final c = r.commands(web: true);
      await expectLater(c.seekTo(3), completes);
      await expectLater(c.hideCaptions(), completes);
    });
  });

  group('native', () {
    test('uses the bridge as it is', () async {
      final r = Recorder();
      final c = r.commands(web: false);
      await c.seekTo(7.25);
      await c.hideCaptions();
      c.lockInput();
      expect(r.direct, isEmpty);
      expect(r.locked, isEmpty);
      expect(r.bridge, ['seekTo(7.25, allowSeekAhead)', 'try{player.unloadModule("captions");player.unloadModule("cc");}catch(e){}']);
    });
  });
}

class _CountingBundle extends CachingAssetBundle {
  _CountingBundle({this.fail = false});
  final bool fail;
  final keys = <String>[];
  int loads = 0;

  @override
  Future<ByteData> load(String key) async {
    loads++;
    keys.add(key);
    if (fail) throw FlutterError('The asset does not exist or has empty data.');
    return ByteData.sublistView(Uint8List.fromList('<html></html>'.codeUnits));
  }
}
