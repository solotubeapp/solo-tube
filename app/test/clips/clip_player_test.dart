import 'package:fake_async/fake_async.dart';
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

  test("YouTube's chrome is masked for a few seconds after a start or a loop", () {
    fakeAsync((async) {
      final pb = make();
      expect(pb.recentlySeeked, isFalse);
      pb.play();
      async.flushMicrotasks();
      expect(pb.recentlySeeked, isTrue, reason: 'YouTube shows its title bar when playback starts');
      expect(pb.firstStartTop, isTrue);
      async.elapse(ClipPlayback.seekMask);
      expect(pb.recentlySeeked, isFalse);
      expect(pb.firstStartTop, isTrue, reason: 'paid-promotion label on the first start');
      async.elapse(ClipPlayback.firstStartMask);
      expect(pb.firstStartTop, isFalse);

      embed.tick(52);
      async.flushMicrotasks();
      expect(pb.recentlySeeked, isTrue, reason: 'the loop is a seek');
      expect(pb.firstStartTop, isFalse, reason: 'only on the first start');
      async.elapse(ClipPlayback.seekMask);
      expect(pb.recentlySeeked, isFalse);

      // Pause and resume: masked again after the resume.
      pb.togglePlay();
      async.flushMicrotasks();
      async.elapse(ClipPlayback.seekMask);
      pb.togglePlay();
      async.flushMicrotasks();
      expect(pb.recentlySeeked, isTrue);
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
}
