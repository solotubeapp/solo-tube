import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/core/app_frame.dart';
import 'package:solo_tube/core/events.dart';
import 'package:solo_tube/data/repository.dart';
import 'package:solo_tube/features/player/player_screen.dart';
import 'package:solo_tube/features/player/player_session.dart';
import 'package:solo_tube/models/models.dart';

import '../support/player_harness.dart';

/// The repository the session reads, with the cases the plain player harness leaves out.
class _Repo extends PlayerRepo {
  Object? videoError;
  bool noSubtitles = false;
  double positionSec = 0;
  bool completed = false;
  final saves = <(double, int, double)>[];

  @override
  Future<VideoDetail> video(String id) async {
    final e = videoError;
    if (e != null) throw e;
    final d = await super.video(id);
    return VideoDetail(card: d.card.withProgress(positionSec, completed), description: '', following: false);
  }

  @override
  Future<List<Cue>> subtitles(String id, String lang) async {
    if (noSubtitles) throw const NotFoundException();
    return super.subtitles(id, lang);
  }

  @override
  Future<void> saveProgress(String id, double positionSec, int durationSec, {double watchedDelta = 0}) async =>
      saves.add((positionSec, durationSec, watchedDelta));
}

/// Records events instead of sending them.
class _Events extends EventLogger {
  _Events(super.ref);
  final logged = <(String, double?)>[];
  @override
  void log(String type, {String? videoId, String? channelId, String? surface, int? rank, String? requestId, double? positionSec, Map<String, Object?>? props}) =>
      logged.add((type, positionSec));
}

PlayerSession _session(WidgetTester t) => (t.state(find.byType(PlayerScreen)) as dynamic).s as PlayerSession;

void main() {
  tearDown(() {
    AppFrame.fullWindow.reset();
    AppFrame.modals.reset();
  });

  group('sentence rules', () {
    const cues = [
      Cue(index: 0, start: 0, end: 2, en: 'a', tr: ''),
      Cue(index: 1, start: 6, end: 8, en: 'b', tr: ''),
    ];

    test('auto-pause: a tick that skips past a sentence end pauses back at that end', () {
      final r = SentenceRules()..autoPause = true;
      expect(r.onPosition(cues, 1, playing: true).isNone, isTrue);
      final a = r.onPosition(cues, 6.5, playing: true);
      expect(a.pauses, isTrue);
      expect(a.seeks, isTrue);
      expect(a.to, closeTo(1.95, 1e-9));
      // Once per sentence.
      expect(r.onPosition(cues, 6.6, playing: true).isNone, isTrue);
    });

    test('paused, or before the first sentence: nothing to do', () {
      final r = SentenceRules()..autoPause = true;
      expect(r.onPosition(cues, 1.99, playing: false).isNone, isTrue);
      const late = [Cue(index: 0, start: 3, end: 5, en: 'a', tr: '')];
      expect(r.onPosition(late, 1, playing: true).isNone, isTrue);
    });
  });

  group('loading', () {
    testWidgets('resumes a couple of seconds before where the learner left off', (t) async {
      final repo = _Repo()..positionSec = 42;
      await pumpPlayer(t, repo: repo);
      final s = _session(t);
      expect(s.position, 40);
      await closePlayer(t);
    });

    testWidgets('a finished video starts over', (t) async {
      final repo = _Repo()
        ..positionSec = 290
        ..completed = true;
      await pumpPlayer(t, repo: repo);
      expect(_session(t).position, 0);
      await closePlayer(t);
    });

    testWidgets('no subtitles in this language: the video plays and says so', (t) async {
      final repo = _Repo()..noSubtitles = true;
      await pumpPlayer(t, repo: repo);
      final s = _session(t);
      expect(s.subtitlesMissing, isTrue);
      expect(s.cues, isEmpty);
      expect(s.loadError, isNull);
      await closePlayer(t);
    });

    testWidgets('a load error can be retried', (t) async {
      final repo = _Repo()..videoError = StateError('offline');
      await pumpPlayer(t, repo: repo);
      final s = _session(t);
      expect(s.loadError, isA<StateError>());
      repo.videoError = null;
      await s.retry();
      expect(s.loadError, isNull);
      expect(s.detail, isNotNull);
      expect(s.cues, hasLength(2));
      await closePlayer(t);
    });
  });

  group('playback', () {
    late _Repo repo;
    late _Events events;

    Future<(PlayerHarness, PlayerSession)> start(WidgetTester t) async {
      repo = _Repo();
      final h = await pumpPlayer(
        t,
        repo: repo,
        overrides: [
          eventsProvider.overrideWith((ref) {
            final e = events = _Events(ref);
            ref.onDispose(e.dispose);
            return e;
          }),
        ],
      );
      return (h, _session(t));
    }

    testWidgets('playing, the end of the video: logged once and the progress saved', (t) async {
      final (h, s) = await start(t);
      await h.state(1);
      expect(s.playing, isTrue);
      expect(s.started, isTrue);
      expect(events.logged.map((e) => e.$1), contains('video_start'));
      await h.at(1);
      await h.at(2);
      await h.at(150);
      await h.state(0); // ended
      await t.pump();
      expect(s.ended, isTrue);
      expect(s.playing, isFalse);
      expect(events.logged.where((e) => e.$1 == 'video_end'), hasLength(1));
      expect(repo.saves.last.$1, 150);
      expect(repo.saves.last.$2, 300);
      // Play again from an ended video: back to the start.
      await s.togglePlay();
      expect(h.page.scripts.last, contains('playVideo'));
      expect(h.page.scripts.any((x) => x.contains('seekTo') && x.contains('0')), isTrue);
      await closePlayer(t);
    });

    testWidgets('watching past 90% logs the end once', (t) async {
      final (h, _) = await start(t);
      await h.state(1);
      await h.at(271);
      await h.at(272);
      expect(events.logged.where((e) => e.$1 == 'video_end'), hasLength(1));
      await closePlayer(t);
    });

    testWidgets('toggle, seek, sentences and speed reach the player', (t) async {
      final (h, s) = await start(t);
      await s.togglePlay();
      expect(h.page.scripts.last, contains('playVideo'));
      await h.state(1);
      await s.togglePlay();
      expect(h.page.scripts.last, contains('pauseVideo'));
      await h.state(2);

      await s.seekBy(5);
      expect(s.position, 5);
      expect(s.index, 1);
      await s.nextSentence(); // already in the last sentence: stays
      expect(s.position, 5);
      await s.seekTo(1);
      await s.nextSentence();
      expect(s.position, 4);
      expect(h.page.scripts.last, contains('playVideo'), reason: 'a paused video plays the sentence');
      await s.replaySentence(0);
      expect(s.position, 0);
      await s.replaySentence(9); // no such sentence
      expect(s.position, 0);
      await s.setRate(0.75);
      expect(s.rate, 0.75);
      expect(h.page.scripts.last, contains('setPlaybackRate'));
      await s.seekTo(1000);
      expect(s.position, 299.5, reason: 'never past the end');
      await closePlayer(t);
    });

    testWidgets('no subtitles: next/previous step five seconds', (t) async {
      repo = _Repo()..noSubtitles = true;
      await pumpPlayer(t, repo: repo);
      final s = _session(t);
      await s.seekTo(20);
      await s.nextSentence();
      expect(s.position, 25);
      await s.previousSentence();
      expect(s.position, 20);
      await closePlayer(t);
    });

    testWidgets('a lookup pauses a playing video and resumes it a second early', (t) async {
      final (h, s) = await start(t);
      await h.state(1);
      await h.at(5);
      await s.beginLookup();
      expect(s.resumesAfterLookup, isTrue);
      expect(h.page.scripts.last, contains('pauseVideo'));
      await h.state(2);
      final before = h.page.scripts.length;
      var finished = false;
      s.endLookup().then((_) => finished = true);
      for (var i = 0; i < 10 && !finished; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(finished, isTrue);
      final after = h.page.scripts.skip(before).join('\n');
      expect(after, contains('seekTo'));
      expect('playVideo'.allMatches(after).length, 2, reason: 'played again after a seek the web may drop');
      expect(s.resumesAfterLookup, isFalse);
      await closePlayer(t);
    });

    testWidgets('a lookup over a paused video leaves it paused', (t) async {
      final (h, s) = await start(t);
      await s.beginLookup();
      final before = h.page.scripts.length;
      await s.endLookup();
      expect(h.page.scripts.skip(before).where((x) => x.contains('playVideo')), isEmpty);
      await closePlayer(t);
    });

    testWidgets('suspend pauses only a playing video; resume plays it again', (t) async {
      final (h, s) = await start(t);
      await s.suspend();
      await s.resume();
      expect(h.page.scripts.where((x) => x.contains('pauseVideo') || x.contains('playVideo')), isEmpty);
      await h.state(1);
      await s.suspend();
      expect(h.page.scripts.last, contains('pauseVideo'));
      await s.resume();
      expect(h.page.scripts.last, contains('playVideo'));
      await closePlayer(t);
    });

    testWidgets('the player reports an error', (t) async {
      final (h, s) = await start(t);
      h.page.send(h.playerId, {'PlayerError': 150});
      await t.pump();
      await t.pump();
      expect(s.playerError, isNotNull);
      await closePlayer(t);
    });

    testWidgets('progress is saved every 30 s while playing', (t) async {
      final (h, _) = await start(t);
      await h.state(1);
      await h.at(10);
      await h.at(11);
      await t.pump(const Duration(seconds: 31));
      expect(repo.saves.map((s) => s.$1), contains(11));
      await closePlayer(t);
    });
  });
}
