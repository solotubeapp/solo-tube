import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/data/clip_ranking.dart';
import 'package:solo_tube/features/clips/clip_logic.dart';
import 'package:solo_tube/features/clips/clip_player.dart';
import 'package:solo_tube/features/clips/clip_text.dart';

import 'fakes.dart';

void main() {
  group('ClipWindow', () {
    final w = ClipWindow(makeClip('a'), track);

    test('keeps only the clip cues, in order', () {
      expect(w.cues.map((c) => c.index), [2, 3, 4, 5]);
    });

    test('current line, with the previous and next lines around it', () {
      final at25 = w.linesAt(25);
      expect(at25.prev?.index, 2);
      expect(at25.current?.index, 3);
      expect(at25.next?.index, 4);
      final first = w.linesAt(10);
      expect(first.prev, isNull, reason: 'nothing before the clip is shown');
      expect(first.current?.index, 2);
      final last = w.linesAt(51.9);
      expect(last.current?.index, 5);
      expect(last.next, isNull, reason: 'nothing after the clip is shown');
    });

    test('cued a little before the start shows the first line', () {
      expect(w.indexAt(9.8), 0);
      expect(w.indexAt(0), 0);
    });

    test('after the end stays on the last line', () => expect(w.indexAt(80), 3));

    test('elapsed and progress are clamped to the clip', () {
      expect(w.elapsed(5), 0);
      expect(w.elapsed(31), 21);
      expect(w.elapsed(99), 42);
      expect(w.progress(31), closeTo(0.5, 1e-9));
      expect(w.progress(99), 1);
    });

    test('a track without the clip cues is empty', () {
      final empty = ClipWindow(makeClip('b', first: 50, last: 60), track);
      expect(empty.isEmpty, isTrue);
      expect(empty.indexAt(20), -1);
      expect(empty.linesAt(20).current, isNull);
    });

    test('chip label', () => expect(clipChipLabel(18.4, 42), 'Clip · 0:18 / 0:42'));
  });

  group('ClipEngagement', () {
    test('view after 1.5 s of playback, complete once at the end', () {
      final e = ClipEngagement(makeClip('a'));
      final events = <String>[];
      for (var t = 10.0; t < 52; t += 0.1) {
        events.addAll(e.onTick(t, playing: true).map((x) => x.type));
      }
      expect(events, ['clip_view', 'clip_complete']);
      expect(e.reachedEnd(51.9), isTrue);
      expect(e.reachedEnd(51.5), isFalse);
      // The loop starts again: no second complete or view.
      e.onSeek();
      for (var t = 10.0; t < 52; t += 0.1) {
        expect(e.onTick(t, playing: true), isEmpty);
      }
      expect(e.loops, greaterThanOrEqualTo(2));
      expect(e.onLeave(), isNull, reason: 'a finished clip is not a skip');
    });

    test('paused time and seeks do not count as watching', () {
      final e = ClipEngagement(makeClip('a'));
      e.onTick(10, playing: false);
      expect(e.onTick(30, playing: false), isEmpty);
      e.onTick(10, playing: true);
      e.onTick(40, playing: true); // a 30 s jump is a seek
      expect(e.watched, 0);
      expect(e.viewed, isFalse);
    });

    test('leaving a viewed clip early is a skip; an unviewed one is not', () {
      final e = ClipEngagement(makeClip('a'));
      for (var t = 10.0; t < 14; t += 0.1) {
        e.onTick(t, playing: true);
      }
      final skip = e.onLeave();
      expect(skip?.type, 'clip_skip');
      expect(skip?.props['watched_sec'], closeTo(4, 0.2));
      expect(ClipEngagement(makeClip('b')).onLeave(), isNull);
    });

    test('replay event', () => expect(ClipEngagement(makeClip('a')).onReplay().type, 'clip_replay'));
  });

  group('ClipPlayback', () {
    late List<(String, String, double)> events;
    late FakePlayback p;

    setUp(() {
      events = [];
      p = FakePlayback(makeClip('a'), onEvent: (c, e, pos) => events.add((c.id, e.type, pos)));
    });
    tearDown(() => p.dispose());

    test('loops back to the start at the end', () async {
      await p.play();
      expect(p.playing, isTrue);
      for (var t = 10.0; t < 52; t += 0.1) {
        p.tick(t);
      }
      await Future<void>.delayed(Duration.zero);
      expect(p.calls, contains('seek:10.0'));
      expect(p.position.value, 10);
      expect(events.map((e) => e.$2), ['clip_view', 'clip_complete']);
    });

    test('a tap pauses, and auto play does not resume a clip paused by the learner', () async {
      await p.play();
      await p.togglePlay();
      expect(p.playing, isFalse);
      expect(p.userPaused, isTrue);
      await p.play();
      expect(p.playing, isFalse);
      await p.togglePlay();
      expect(p.playing, isTrue);
      expect(p.userPaused, isFalse);
    });

    test('replay seeks to the start, plays and logs it', () async {
      await p.play();
      p.tick(30);
      await p.replay();
      expect(p.calls.sublist(p.calls.length - 2), ['seek:10.0', 'play']);
      expect(events.last.$2, 'clip_replay');
    });

    test('word-sheet replay stays inside the clip', () async {
      await p.replayFrom(2);
      expect(p.calls, contains('seek:10.0'));
    });

    test('blocked autoplay shows tap-to-play; a tap plays', () async {
      ClipPlayback.autoplayGrace = const Duration(milliseconds: 20);
      addTearDown(() => ClipPlayback.autoplayGrace = const Duration(milliseconds: 2500));
      p.autoStart = false;
      await p.play();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(p.needsTap, isTrue);
      p.autoStart = true;
      await p.togglePlay();
      expect(p.needsTap, isFalse);
      expect(p.playing, isTrue);
    });

    test('an error stops play requests', () async {
      p.fail();
      await p.play();
      expect(p.calls, isNot(contains('play')));
      expect(p.failed, isTrue);
    });
  });

  group('saved words', () {
    test('matches form, case, punctuation and plural', () {
      final saved = {'time', 'second'};
      expect(isSavedWord('Time', saved), isTrue);
      expect(isSavedWord('second.', saved), isTrue);
      expect(isSavedWord('seconds', saved), isTrue);
      expect(isSavedWord('train', saved), isFalse);
      expect(isSavedWord('time', const {}), isFalse);
    });
  });

  group('on-device ranking (static preview)', () {
    final now = DateTime.utc(2026, 12, 18);
    test('spreads videos and puts seen clips last', () {
      final clips = [
        for (var i = 0; i < 4; i++) makeClip('a$i', videoId: 'vidA0000000', quality: 0.9 - i * 0.01),
        makeClip('b0', videoId: 'vidB0000000', quality: 0.3, channel: 'UCother00000000000000002'),
        makeClip('b1', videoId: 'vidB0000000', quality: 0.2, channel: 'UCother00000000000000002'),
      ];
      final out = rankClips(clips, level: 7, topics: const [5], follows: const {}, seen: {'a0'}, now: now);
      expect(out.length, 6);
      expect(out.last.id, 'a0');
      expect(out.first.id, 'a1');
      for (var i = 1; i < 3; i++) {
        expect(out[i].videoId, isNot(out[i - 1].videoId));
      }
    });

    test('prefers the learner topics, level and followed channels', () {
      final onTopic = makeClip('t', topics: const {5: 1}, level: 7.3);
      final offTopic = makeClip('o', topics: const {9: 1}, level: 7.3, videoId: 'vidO0000000');
      final hard = makeClip('h', level: 9.8, videoId: 'vidH0000000');
      double score(c, {Set<String> follows = const {}}) => clipScore(c, level: 7, topics: const [5], follows: follows, now: now);
      expect(score(onTopic), greaterThan(score(offTopic)));
      expect(score(onTopic), greaterThan(score(hard)));
      expect(score(onTopic, follows: {onTopic.channel.id}), greaterThan(score(onTopic)));
      expect(clipScore(onTopic, level: 7, topics: const [5], follows: const {}, seen: true, now: now), lessThan(0));
    });

    test('far-off levels are left out', () {
      final out = rankClips([makeClip('easy', level: 1), makeClip('ok', level: 6)], level: 7, topics: const [], follows: const {}, now: now);
      expect(out.map((c) => c.id), ['ok']);
    });

    test('following: followed channels, newest video first, clips in order', () {
      final f = 'UCchannel000000000000001';
      final clips = [
        makeClip('old2', videoId: 'vidOld00000', start: 90, end: 120, published: DateTime.utc(2026, 1, 1)),
        makeClip('new1', videoId: 'vidNew00000', start: 5, end: 40, published: DateTime.utc(2026, 12, 1)),
        makeClip('old1', videoId: 'vidOld00000', start: 10, end: 40, published: DateTime.utc(2026, 1, 1)),
        makeClip('other', videoId: 'vidX0000000', channel: 'UCother00000000000000002'),
      ];
      expect(followingClips(clips, {f}).map((c) => c.id), ['new1', 'old1', 'old2']);
      expect(followingClips(clips, {}), isEmpty);
    });
  });
}
