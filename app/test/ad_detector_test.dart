import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/features/player/ad_detector.dart';
import 'package:solo_tube/features/player/player_session.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

const ours = 'm4sSThxGQL4';
const ourDuration = 917.0;

/// Feeds readings every [step] like the session's timer does.
class Feed {
  Feed(this.d, {this.step = const Duration(milliseconds: 250)});
  final AdDetector d;
  final Duration step;
  Duration now = Duration.zero;
  final changes = <Duration>[];

  /// Reads [n] times; [time] gives the clock at each reading.
  void run(
    int n, {
    PlayerState state = PlayerState.playing,
    double Function(Duration at)? time,
    double duration = ourDuration,
    String id = ours,
  }) {
    for (var i = 0; i < n; i++) {
      now += step;
      final t = time?.call(now) ?? 0;
      if (d.add(AdSample(at: now, state: state, time: t, duration: duration, videoId: id))) changes.add(now);
    }
  }

  /// Our video playing at normal speed from [from] seconds.
  double Function(Duration) playing(double from) {
    final start = now;
    return (at) => from + (at - start).inMilliseconds / 1000;
  }
}

AdDetector detector() => AdDetector(videoId: ours, expectedDuration: ourDuration);

void main() {
  group('no ad', () {
    test('normal playback, pauses, buffering and cueing never count', () {
      final f = Feed(detector());
      f.run(40, time: f.playing(10));
      f.run(40, state: PlayerState.paused, time: (_) => 20);
      f.run(40, state: PlayerState.buffering, time: (_) => 20);
      f.run(20, state: PlayerState.cued, time: (_) => 0);
      f.run(20, state: PlayerState.ended, time: (_) => ourDuration);
      expect(f.changes, isEmpty);
      expect(f.d.suspect, isFalse);
    });

    test('a long stall reported as BUFFERING is not an ad', () {
      final f = Feed(detector());
      f.run(8, time: f.playing(30));
      f.run(80, state: PlayerState.buffering, time: (_) => 32); // 20 s stall
      expect(f.d.showing, isFalse);
    });

    test('our own seeks: the clock may stand still or jump', () {
      final d = detector();
      final f = Feed(d);
      f.run(8, time: f.playing(30));
      // Loop: jump back, the player reports PLAYING on the old time for a moment.
      d.noteSeek(f.now);
      f.run(7, time: (_) => 31.9); // 1.75 s frozen inside the grace
      f.run(8, time: f.playing(30));
      expect(d.showing, isFalse);
      expect(d.suspect, isFalse);
    });

    test('a tab in the background (readings far apart) is not a frozen clock', () {
      final f = Feed(detector(), step: const Duration(seconds: 3));
      f.run(10, time: (_) => 40);
      expect(f.d.showing, isFalse);
    });

    test('unknown metadata (empty id, zero duration) is ignored', () {
      final f = Feed(detector());
      f.run(20, time: f.playing(0), id: '', duration: 0);
      expect(f.d.showing, isFalse);
    });

    test('duration within the tolerance is ours', () {
      final f = Feed(detector());
      f.run(20, time: f.playing(0), duration: ourDuration + 1.2);
      expect(f.d.showing, isFalse);
    });

    test('before the first play an odd id or duration never lifts the mask', () {
      final f = Feed(detector());
      f.run(20, state: PlayerState.cued, id: 'adAdAdAdAd1', duration: 15);
      f.run(20, state: PlayerState.unStarted, id: 'adAdAdAdAd1', duration: 15);
      expect(f.d.showing, isFalse);
    });

    test('unknown catalog duration: the duration signal is off', () {
      final f = Feed(AdDetector(videoId: ours));
      f.run(20, time: f.playing(0), duration: 30);
      expect(f.d.showing, isFalse);
    });
  });

  group('ad', () {
    test('another video id: an ad after the hold time, and over on our id', () {
      final f = Feed(detector());
      f.run(1, time: (_) => 0, id: 'adAdAdAdAd1', duration: 15);
      expect(f.d.showing, isFalse);
      expect(f.d.suspect, isTrue); // rules and progress already wait
      f.run(3, time: f.playing(0), id: 'adAdAdAdAd1', duration: 15);
      expect(f.d.showing, isTrue);
      expect(f.d.reason, AdSignal.otherVideo);
      // The ad plays, is paused, buffers: still an ad.
      f.run(20, time: f.playing(1), id: 'adAdAdAdAd1', duration: 15);
      f.run(8, state: PlayerState.paused, time: (_) => 6, id: 'adAdAdAdAd1', duration: 15);
      f.run(8, state: PlayerState.buffering, time: (_) => 6, id: 'adAdAdAdAd1', duration: 15);
      expect(f.d.showing, isTrue);
      // Our video is back: the first reading ends the ad.
      f.run(1, state: PlayerState.buffering, time: (_) => 0);
      expect(f.d.showing, isFalse);
      expect(f.changes.length, 2);
    });

    test('our id but the ad\'s duration and clock (pre-roll)', () {
      final f = Feed(detector());
      f.run(4, time: f.playing(0), duration: 15.2);
      expect(f.d.showing, isTrue);
      expect(f.d.reason, AdSignal.otherDuration);
      f.run(40, time: f.playing(1), duration: 15.2);
      expect(f.d.showing, isTrue);
      f.run(1, time: f.playing(0));
      expect(f.d.showing, isFalse);
    });

    test('mid-roll that keeps our data: frozen clock while PLAYING', () {
      final f = Feed(detector());
      f.run(20, time: f.playing(100));
      final frozenAt = f.now;
      f.run(30, time: (_) => 105); // our clock stops, the player says PLAYING
      expect(f.d.showing, isTrue);
      expect(f.d.reason, AdSignal.frozenClock);
      expect(f.changes.first - frozenAt, lessThanOrEqualTo(const Duration(seconds: 3)));
      // The user pauses the ad: still an ad.
      f.run(8, state: PlayerState.paused, time: (_) => 105);
      expect(f.d.showing, isTrue);
      // Our clock moves again.
      f.run(1, time: (_) => 105);
      f.run(1, time: (_) => 105.25);
      expect(f.d.showing, isFalse);
    });

    test('an ad is not entered on a single stray reading', () {
      final f = Feed(detector());
      f.run(8, time: f.playing(10));
      f.run(1, time: (_) => 12, id: 'adAdAdAdAd1');
      f.run(8, time: f.playing(12.25));
      expect(f.changes, isEmpty);
      expect(f.d.suspect, isFalse);
    });

    test('a wrong catalog duration is trusted away after 90 s of our video', () {
      final f = Feed(detector());
      f.run(4, time: f.playing(0), duration: 600);
      expect(f.d.showing, isTrue);
      f.run(4 * 89, time: f.playing(1), duration: 600);
      expect(f.d.showing, isTrue);
      f.run(4 * 2, time: f.playing(90), duration: 600);
      expect(f.d.showing, isFalse);
      expect(f.d.expectedDuration, 600);
      f.run(20, time: f.playing(92), duration: 600);
      expect(f.d.showing, isFalse);
    });

    test('a seek during the grace window does not hide a real ad id', () {
      final d = detector();
      final f = Feed(d);
      d.noteSeek(f.now);
      f.run(4, time: (_) => 0, id: 'adAdAdAdAd1', duration: 15);
      expect(d.showing, isTrue);
    });
  });

  group('parseNativeAdProbe', () {
    const at = Duration(seconds: 1);
    test('iOS: a plain JSON string', () {
      final s = parseNativeAdProbe(at, '{"s":1,"t":12.5,"d":917,"v":"m4sSThxGQL4"}')!;
      expect(s.state, PlayerState.playing);
      expect(s.time, 12.5);
      expect(s.duration, 917);
      expect(s.videoId, ours);
      expect(s.at, at);
    });
    test('Android: the JSON string quoted once more', () {
      final s = parseNativeAdProbe(at, r'"{\"s\":2,\"t\":3,\"d\":0,\"v\":\"\"}"')!;
      expect(s.state, PlayerState.paused);
      expect(s.videoId, '');
    });
    test('unreadable results', () {
      expect(parseNativeAdProbe(at, ''), isNull);
      expect(parseNativeAdProbe(at, '""'), isNull);
      expect(parseNativeAdProbe(at, null), isNull);
      expect(parseNativeAdProbe(at, 'nonsense'), isNull);
    });
  });
}
