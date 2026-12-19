import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/features/dictation/dictation_audio.dart';
import 'package:solo_tube/features/dictation/dictation_items.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../support/fake_embed.dart';

DictationItem item(String video, int cue, double start, double end) =>
    DictationItem(videoId: video, videoTitle: 'Video $video', cue: cue, start: start, end: end, en: 'Line $cue.', tr: '');

void main() {
  late FakeEmbed embed;
  late YoutubeSegmentAudio audio;

  setUp(() {
    embed = FakeEmbed();
    audio = YoutubeSegmentAudio(embed: embed);
  });
  tearDown(() => audio.dispose());

  test('the first sentence is cued, then played from its start and stopped at its end', () {
    fakeAsync((async) {
      audio.prepare(item('v1', 3, 20, 24));
      async.flushMicrotasks();
      expect(embed.log, ['cue v1 19.85']);
      audio.play();
      async.flushMicrotasks();
      expect(embed.seeks, ['seek 19.85']);
      expect(audio.playing, isTrue);
      embed.tick(22);
      expect(audio.playing, isTrue);
      embed.tick(24.4);
      async.flushMicrotasks();
      expect(audio.playing, isFalse, reason: 'stops after the sentence (+ a little air)');
      expect(embed.log.last, 'pause');
    });
  });

  test('Replay seeks back to the sentence start; a stale position from before the seek does not stop it', () {
    fakeAsync((async) {
      audio.prepare(item('v1', 3, 20, 24));
      audio.play();
      async.flushMicrotasks();
      embed.tick(24.4); // auto-stop
      async.flushMicrotasks();
      embed.log.clear();

      embed.seeksLand = false;
      audio.play(); // Replay
      async.flushMicrotasks();
      expect(embed.seeks, ['seek 19.85']);
      embed.tick(24.5); // where the player was before the seek landed
      expect(audio.playing, isTrue);
      embed.tick(19.9); // landed
      embed.tick(23);
      expect(audio.playing, isTrue);
      embed.tick(24.36);
      expect(audio.playing, isFalse);
    });
  });

  test('the next sentence of the same video starts at its own start, not where the last one stopped', () {
    fakeAsync((async) {
      audio.prepare(item('v1', 3, 20, 24));
      audio.play();
      async.flushMicrotasks();
      embed.tick(24.4);
      async.flushMicrotasks();

      audio.prepare(item('v1', 9, 61, 65.5));
      audio.play();
      async.flushMicrotasks();
      expect(embed.log.where((l) => l.startsWith('cue') || l.startsWith('load')), ['cue v1 19.85'], reason: 'same video: no reload');
      expect(embed.seeks.last, 'seek 60.85');
      embed.tick(62);
      expect(audio.playing, isTrue);
      embed.tick(65.9);
      expect(audio.playing, isFalse);
    });
  });

  test('a sentence of another video loads that video at the sentence start', () {
    fakeAsync((async) {
      audio.prepare(item('v1', 3, 20, 24));
      async.flushMicrotasks();
      audio.prepare(item('v2', 1, 5, 8));
      async.flushMicrotasks();
      expect(embed.log, ['cue v1 19.85', 'cue v2 4.85']);
      audio.play();
      async.flushMicrotasks();
      expect(embed.seeks, ['seek 4.85']);
    });
  });

  test('slow speed is applied when playback starts and when toggled', () {
    fakeAsync((async) {
      audio.prepare(item('v1', 3, 20, 24));
      audio.setSlow(true);
      audio.play();
      async.flushMicrotasks();
      expect(embed.log, contains('rate $dictationSlowRate'));
      audio.setSlow(false);
      async.flushMicrotasks();
      expect(embed.log.last, 'rate 1.0');
    });
  });

  test('an unplayable video is reported', () {
    fakeAsync((async) {
      audio.prepare(item('v1', 3, 20, 24));
      audio.play();
      async.flushMicrotasks();
      embed.setState(PlayerState.unknown, error: YoutubeError.notEmbeddable);
      expect(audio.failed, isTrue);
      expect(audio.playing, isFalse);
    });
  });

  test('the player page loads again, empty: the sentence is cued again and stops (QA round 6)', () {
    fakeAsync((async) {
      audio.prepare(item('v1', 3, 20, 24));
      audio.play();
      async.flushMicrotasks();
      expect(audio.playing, isTrue);
      embed.log.clear();
      embed.reloaded();
      async.flushMicrotasks();
      expect(embed.log, ['cue v1 19.85']);
      expect(audio.playing, isFalse);
      // Playing it again seeks in the re-cued video.
      audio.play();
      async.flushMicrotasks();
      expect(embed.seeks, ['seek 19.85']);
      expect(audio.playing, isTrue);
    });
  });

  test('a reload before any sentence was prepared does nothing', () {
    fakeAsync((async) {
      embed.reloaded();
      async.flushMicrotasks();
      expect(embed.log, isEmpty);
    });
  });
}
