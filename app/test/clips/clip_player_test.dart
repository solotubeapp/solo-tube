import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/features/clips/clip_logic.dart';
import 'package:solo_tube/features/clips/clip_player.dart';
import 'package:solo_tube/models/clip.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../support/fake_embed.dart';
import 'fakes.dart';

void main() {
  late FakeEmbed embed;
  late List<String> events;

  YoutubeClipPlayback make({double start = 10, double end = 52}) {
    embed = FakeEmbed();
    events = [];
    return YoutubeClipPlayback(
      makeClip('a', start: start, end: end),
      onEvent: (Clip c, ClipEvent e, double at) => events.add(e.type),
      embed: embed,
    );
  }

  test('cued at the clip start; captions hidden whenever playback starts', () {
    fakeAsync((async) {
      final pb = make();
      expect(embed.log, ['cue vid00000001 10.0']);
      pb.play();
      async.flushMicrotasks();
      expect(pb.playing, isTrue);
      expect(embed.log, ['cue vid00000001 10.0', 'play', 'hideCaptions']);
      pb.dispose();
      async.flushMicrotasks();
      expect(embed.closed, isTrue);
    });
  });

  test('loops back to the start once at the end, even with ticks from before the seek landed', () {
    fakeAsync((async) {
      final pb = make();
      pb.play();
      async.flushMicrotasks();
      embed.seeksLand = false; // the seek is in flight
      for (var t = 51.8; t < 53; t += 0.25) {
        embed.tick(t);
        async.flushMicrotasks();
      }
      expect(embed.seeks, ['seek 10.0'], reason: 'one loop, not one per tick');
      expect(events, contains('clip_complete'));

      // It lands: playing on from the start, and the next end loops again.
      embed.tick(10.1);
      for (var t = 11.0; t <= 52; t += 0.5) {
        embed.tick(t);
      }
      async.flushMicrotasks();
      expect(embed.seeks, ['seek 10.0', 'seek 10.0']);
      pb.dispose();
    });
  });

  test('a seek that never lands is asked again after a while, not every tick', () {
    fakeAsync((async) {
      final pb = make();
      pb.play();
      async.flushMicrotasks();
      embed.seeksLand = false;
      for (var i = 0; i < 12; i++) {
        embed.tick(52.0 + i * 0.25);
        async.elapse(const Duration(milliseconds: 250));
      }
      expect(embed.seeks, ['seek 10.0', 'seek 10.0'], reason: '3 s of ticks at the end: one retry after 2.5 s');
      pb.dispose();
    });
  });

  test('replay and replaying one line seek inside the clip and play', () {
    fakeAsync((async) {
      final pb = make();
      pb.replay();
      async.flushMicrotasks();
      pb.replayFrom(3); // before the clip: clamped to its start
      async.flushMicrotasks();
      pb.replayFrom(31);
      async.flushMicrotasks();
      expect(embed.seeks, ['seek 10.0', 'seek 10.0', 'seek 31.0']);
      expect(pb.playing, isTrue);
      pb.dispose();
    });
  });

  test("on the web, our centre button covers YouTube's centre control for a few seconds after a start, a loop or a resume", () {
    ClipPlayback.web = true;
    addTearDown(() => ClipPlayback.web = kIsWeb);
    fakeAsync((async) {
      final pb = make();
      expect(pb.youtubeCentreUp, isFalse);
      pb.play();
      async.flushMicrotasks();
      expect(pb.youtubeCentreUp, isTrue, reason: 'YouTube shows its play/pause disc when playback starts');
      async.elapse(ClipPlayback.centreShow);
      expect(pb.youtubeCentreUp, isFalse);

      embed.tick(52);
      async.flushMicrotasks();
      expect(pb.youtubeCentreUp, isTrue, reason: 'the loop is a seek');
      async.elapse(ClipPlayback.centreShow);
      expect(pb.youtubeCentreUp, isFalse);

      pb.togglePlay();
      async.flushMicrotasks();
      async.elapse(ClipPlayback.centreShow);
      pb.togglePlay();
      async.flushMicrotasks();
      expect(pb.youtubeCentreUp, isTrue, reason: 'resume');
      pb.dispose();
    });
  });

  test('in the app the YouTube UI is hidden inside the frame, so no centre cover is needed', () {
    ClipPlayback.web = false;
    addTearDown(() => ClipPlayback.web = kIsWeb);
    fakeAsync((async) {
      final pb = make();
      pb.play();
      async.flushMicrotasks();
      expect(pb.youtubeCentreUp, isFalse);
      embed.tick(52);
      async.flushMicrotasks();
      expect(pb.youtubeCentreUp, isFalse);
      pb.dispose();
    });
  });

  test('the video ending (clip at the very end of a video) loops too', () {
    fakeAsync((async) {
      final pb = make();
      pb.play();
      async.flushMicrotasks();
      embed.setState(PlayerState.ended);
      async.flushMicrotasks();
      expect(embed.seeks, ['seek 10.0']);
      expect(embed.log.sublist(embed.log.indexOf('seek 10.0')), containsAllInOrder(['seek 10.0', 'play']));
      expect(pb.playing, isTrue);
      pb.dispose();
    });
  });

  test("the empty frame's \"invalid parameter\" report (web, before the clip is cued) does not fail the clip", () {
    fakeAsync((async) {
      final pb = make();
      pb.play();
      async.flushMicrotasks();
      embed.setState(PlayerState.unknown, error: YoutubeError.invalidParam);
      async.flushMicrotasks();
      expect(pb.failed, isFalse);
      pb.dispose();
    });
  });

  test('a streaming error (5) mid-clip is retried once where it was, the second one fails the clip', () {
    fakeAsync((async) {
      final pb = make();
      pb.play();
      async.flushMicrotasks();
      embed.tick(30);
      async.flushMicrotasks();
      embed.log.clear();
      embed.setState(PlayerState.unknown, error: YoutubeError.html5Error);
      async.flushMicrotasks();
      async.elapse(Duration.zero);
      expect(pb.failed, isFalse);
      expect(embed.log.where((c) => c.startsWith("cue")), isNotEmpty, reason: 'cued again');
      embed.setState(PlayerState.playing);
      async.flushMicrotasks();
      embed.setState(PlayerState.unknown, error: YoutubeError.html5Error);
      async.flushMicrotasks();
      expect(pb.failed, isTrue);
      pb.dispose();
    });
  });

  test('a player error shows the clip as failed', () {
    fakeAsync((async) {
      final pb = make();
      embed.setState(PlayerState.unknown, error: YoutubeError.notEmbeddable);
      expect(pb.failed, isTrue);
      pb.dispose();
    });
  });

  group('the player page loads again, empty (QA round 6 iPhone H1)', () {
    test('a playing clip is cued where it was and plays on', () {
      fakeAsync((async) {
        final pb = make();
        pb.play();
        async.flushMicrotasks();
        embed.tick(18.5);
        embed.log.clear();
        embed.reloaded();
        async.flushMicrotasks();
        expect(embed.log, ['cue vid00000001 18.5', 'play', 'hideCaptions']);
        expect(pb.playing, isTrue);
        pb.dispose();
      });
    });

    test('a clip the learner paused is cued where it was and stays paused', () {
      fakeAsync((async) {
        final pb = make();
        pb.play();
        async.flushMicrotasks();
        embed.tick(30);
        pb.togglePlay(); // the learner pauses it
        async.flushMicrotasks();
        embed.log.clear();
        embed.reloaded();
        async.flushMicrotasks();
        expect(embed.log, ['cue vid00000001 30.0']);
        expect(pb.playing, isFalse);
        pb.dispose();
      });
    });

    test('a position outside the clip (a stale tick) cues the clip at its edge', () {
      fakeAsync((async) {
        final pb = make();
        embed.tick(3);
        embed.log.clear();
        embed.reloaded();
        async.flushMicrotasks();
        expect(embed.log, ['cue vid00000001 10.0']);
        pb.dispose();
      });
    });
  });

  group('ads (QA round 8 iPhone M2, Android M1)', () {
    /// Plays the clip with the player reporting our video, then an ad.
    YoutubeClipPlayback playThenAd(FakeAsync async, {bool web = false}) {
      ClipPlayback.web = web;
      addTearDown(() => ClipPlayback.web = kIsWeb);
      final pb = make();
      embed.now = () => async.elapsed;
      embed.reportedVideoId = 'vid00000001';
      embed.reportedDuration = 860;
      pb.play();
      async.flushMicrotasks();
      for (var t = 10.0; t < 14; t += 0.5) {
        embed.tick(t);
        async.elapse(const Duration(milliseconds: 500));
      }
      expect(pb.adShowing, isFalse);
      expect(pb.position.value, closeTo(13.5, 0.01));
      // A mid-roll ad: another video, its own clock from 0.
      embed.reportedVideoId = 'adVideo0001';
      embed.reportedDuration = 30;
      return pb;
    }

    test('during an ad: the crop lifts and taps reach YouTube; the clip stands still; then it starts again', () {
      fakeAsync((async) {
        final pb = playThenAd(async);
        events.clear();
        embed.log.clear();
        for (var t = 0.0; t < 3; t += 0.25) {
          embed.tick(t);
          async.elapse(const Duration(milliseconds: 250));
        }
        expect(pb.adShowing, isTrue);
        expect(embed.log, contains('ad true'));
        expect(pb.position.value, closeTo(13.5, 0.01), reason: 'counter, lines and progress stand still');
        expect(pb.youtubeCentreUp, isFalse, reason: 'nothing over YouTube\'s ad UI');
        // A long ad reaches the clip's end time: no loop, no events.
        for (var t = 40.0; t < 53; t += 0.5) {
          embed.tick(t);
          async.elapse(const Duration(milliseconds: 250));
        }
        expect(embed.seeks, isEmpty, reason: 'no loop during the ad');
        expect(events, isEmpty);
        // The speed waits for the clip.
        pb.setRate(1.5);
        async.flushMicrotasks();
        expect(embed.log.where((l) => l.startsWith('rate')), isEmpty);
        // Our video is back.
        embed.reportedVideoId = 'vid00000001';
        embed.reportedDuration = 860;
        embed.tick(13.6);
        async.elapse(const Duration(milliseconds: 600));
        expect(pb.adShowing, isFalse);
        expect(embed.log, containsAllInOrder(['ad false', 'seek 10.0']));
        expect(embed.log, contains('rate 1.5'));
        expect(pb.position.value, closeTo(10, 0.7), reason: 'from the clip start');
        pb.dispose();
      });
    });

    test('on the web the player is read before each tick: the ad\'s first tick never moves the clip', () {
      fakeAsync((async) {
        final pb = playThenAd(async, web: true);
        embed.tick(0.1);
        async.flushMicrotasks();
        expect(pb.position.value, closeTo(13.5, 0.01));
        async.elapse(const Duration(seconds: 1));
        embed.tick(0.6);
        async.flushMicrotasks();
        expect(pb.adShowing, isTrue);
        expect(pb.position.value, closeTo(13.5, 0.01));
        pb.dispose();
      });
    });

    test('a clip at rest is not read', () {
      fakeAsync((async) {
        make();
        embed.now = () => async.elapsed;
        final before = embed.readings;
        async.elapse(const Duration(seconds: 3));
        expect(embed.readings, before, reason: 'cued, not playing');
      });
    });
  });
}
