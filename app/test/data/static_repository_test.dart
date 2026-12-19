import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/data/repository.dart';
import 'package:solo_tube/data/static_repository.dart';
import 'package:solo_tube/models/clip.dart';
import 'package:solo_tube/models/community_models.dart';
import 'package:solo_tube/models/discover_models.dart';
import 'package:solo_tube/models/explain_dictation.dart';
import 'package:solo_tube/models/fsrs.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/models/premium.dart';

Map<String, Object?> _video(String id, String channel, {double level = 5, String published = '2026-12-01T10:00:00Z', double popularity = 0.5, List<int> topics = const [1]}) => {
  'id': id,
  'title': 'Video $id',
  'duration_sec': 100,
  'published_at': published,
  'level': level,
  'topic_ids': topics,
  'topic_weights': {for (final t in topics) '$t': 1.0},
  'popularity': popularity,
  'description': 'About $id',
  'channel': {'id': channel, 'title': 'Channel $channel'},
};

final _catalog = {
  'videos': [
    _video('a', 'UC1', published: '2026-12-10T10:00:00Z', popularity: 0.2),
    _video('b', 'UC1', published: '2026-12-05T10:00:00Z', popularity: 0.9, topics: [2]),
    _video('c', 'UC2', published: '2026-12-08T10:00:00Z', popularity: 0.5, level: 6.5),
  ],
};

Map<String, Object?> _clip(String id, String videoId, double start, {String published = '2026-12-01T10:00:00Z'}) => {
  'id': id,
  'video_id': videoId,
  'start_sec': start,
  'end_sec': start + 10,
  'first_cue': 0,
  'last_cue': 1,
  'video': {..._video(videoId, 'UC1'), 'published_at': published},
};

/// Serves the snapshot. [dict] null: the dictionary request fails (offline).
class _Snapshot implements HttpClientAdapter {
  Object? dict = {
    'entries': {
      'run': {'lemma': 'run', 'meaning': 'chạy'},
    },
    'forms': {'running': 'run'},
  };
  Object? explain;
  bool explainOffline = false;
  final paths = <String>[];

  /// More files by name (theme.json, channel_vote.json...).
  final files = <String, Object?>{};

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    final path = o.uri.path;
    paths.add(path);
    Object? data;
    if (path.endsWith('/catalog.json')) data = _catalog;
    if (path.endsWith('/dict.vi.json')) {
      if (dict == null) throw DioException.connectionError(requestOptions: o, reason: 'offline');
      data = dict;
    }
    if (path.endsWith('/clips.json')) {
      data = {
        'clips': [_clip('k1', 'a', 30), _clip('k2', 'a', 5), _clip('k3', 'b', 0, published: '2026-12-09T10:00:00Z'), _clip('k4', 'c', 0)],
      };
    }
    if (path.contains('/explain/')) {
      if (explainOffline) throw DioException.connectionError(requestOptions: o, reason: 'offline');
      data = explain;
    }
    if (path.contains('/subs/a.vi.json')) {
      data = {
        'cues': [
          {'i': 0, 's': 0, 'e': 2, 'en': 'Hi', 'tr': 'Chào'},
        ],
      };
    }
    for (final f in files.entries) {
      if (path.endsWith('/${f.key}')) data = f.value;
    }
    if (data == null) return ResponseBody.fromString('not found', 404);
    return ResponseBody.fromString(jsonEncode(data), 200);
  }

  @override
  void close({bool force = false}) {}
}

final _now = DateTime(2026, 12, 18, 12);

Future<(StaticRepository, LocalStore, _Snapshot)> _repo([Map<String, Object> prefs = const {}, List<double>? watched]) async {
  SharedPreferences.setMockInitialValues({'level': 5.0, ...prefs});
  final local = await LocalStore.open();
  final snap = _Snapshot();
  final repo = StaticRepository(local, dio: Dio()..httpClientAdapter = snap, base: 'http://snap', now: () => _now, onWatched: watched?.add);
  return (repo, local, snap);
}

String _progress(Map<String, List<num>> p) => jsonEncode(p);

void main() {
  group('profile', () {
    test('me reflects the device; updateProfile writes only what is given', () async {
      final (repo, local, _) = await _repo();
      var me = await repo.me();
      expect(me.isAnonymous, isTrue);
      expect(me.onboarded, isFalse);
      expect(me.nativeLang, 'vi');

      me = await repo.updateProfile(nativeLang: 'ja', level: 3, topics: [2], onboarded: true);
      expect(me.nativeLang, 'ja');
      expect(me.level, 3);
      expect(me.topics, [2]);
      expect(me.onboarded, isTrue);

      me = await repo.updateProfile();
      expect(me.nativeLang, 'ja', reason: 'nothing given, nothing changed');
      expect(local.onboarded, isTrue);
    });

    test('deleteAccount clears the device', () async {
      final (repo, local, _) = await _repo({'onboarded': true});
      await repo.deleteAccount();
      expect(local.onboarded, isFalse);
    });
  });

  group('feeds and videos', () {
    test('following: followed channels, newest first; trending: most popular first', () async {
      final (repo, _, _) = await _repo({
        'follows': ['UC1'],
      });
      expect((await repo.feed(FeedTab.following)).items.map((v) => v.id), ['a', 'b']);
      expect((await repo.feed(FeedTab.trending)).items.map((v) => v.id), ['b', 'c', 'a']);
      expect((await repo.feed(FeedTab.trending, cursor: 'x')).items, isEmpty, reason: 'one page');
    });

    test('for you leaves out finished videos', () async {
      final (repo, _, _) = await _repo({
        'progress': _progress({
          'a': [95, 100, 1],
        }),
      });
      final ids = (await repo.feed(FeedTab.forYou)).items.map((v) => v.id);
      expect(ids, isNot(contains('a')));
      expect(ids, containsAll(['b', 'c']));
    });

    test('continue watching: the latest unfinished video still in the snapshot', () async {
      final (repo, _, _) = await _repo({
        'progress': _progress({
          'gone': [50, 100, 9], // newest, but no longer in the snapshot
          'b': [40, 100, 5],
          'a': [95, 100, 8], // finished
          'c': [5, 100, 7], // barely started
        }),
      });
      final v = await repo.continueWatching();
      expect(v?.id, 'b');
      expect(v?.positionSec, 40);
      expect(v?.completed, isFalse);
    });

    test('continue watching: nothing to continue', () async {
      final (repo, _, _) = await _repo();
      expect(await repo.continueWatching(), isNull);
    });

    test('video detail carries progress and follow state; unknown ids are NotFound', () async {
      final (repo, _, _) = await _repo({
        'follows': ['UC1'],
        'progress': _progress({
          'a': [90, 100, 1],
        }),
      });
      final d = await repo.video('a');
      expect(d.following, isTrue);
      expect(d.description, 'About a');
      expect(d.card.completed, isTrue);
      await expectLater(repo.video('zzz'), throwsA(isA<NotFoundException>()));
    });

    test('related: same topic first, never the video itself', () async {
      final (repo, _, _) = await _repo();
      final r = await repo.related('a');
      expect(r.map((v) => v.id), isNot(contains('a')));
      expect(r.first.id, 'c', reason: 'shares topic 1');
    });

    test('saveProgress stores the position and reports watched seconds', () async {
      final watched = <double>[];
      final (repo, local, _) = await _repo(const {}, watched);
      await repo.saveProgress('a', 30, 100, watchedDelta: 12);
      await repo.saveProgress('a', 31, 100);
      expect(local.progress['a']?.take(2), [31, 100]);
      expect(watched, [12]);
    });
  });

  group('dictionary', () {
    test('a form finds its lemma; a missing word is NotFound', () async {
      final (repo, _, _) = await _repo();
      expect((await repo.lookup('Running', 'vi')).meaning, 'chạy');
      expect((await repo.lookup('run', 'vi')).lemma, 'run');
      await expectLater(repo.lookup('zebra', 'vi'), throwsA(isA<NotFoundException>()));
    });

    test('a failed dictionary load is retried on the next lookup', () async {
      final (repo, _, snap) = await _repo();
      final dict = snap.dict;
      snap.dict = null;
      await expectLater(repo.lookup('run', 'vi'), throwsA(isA<DioException>()));
      snap.dict = dict;
      expect((await repo.lookup('run', 'vi')).meaning, 'chạy');
    });
  });

  group('learner state stays on the device', () {
    test('sync calls are no-ops', () async {
      final (repo, _, snap) = await _repo();
      expect(repo.syncsLearnerState, isFalse);
      final d = await repo.wordsSince('7');
      expect(d.cursor, '7');
      expect(d.hasMore, isFalse);
      await repo.putWord(
        SavedWord(
          word: 'run',
          entry: const DictEntry(lemma: 'run', ipaUs: '', ipaUk: '', pos: '', meaning: '', definition: '', tip: ''),
          sentence: '',
          videoId: 'a',
          at: 0,
          savedAt: DateTime(2026),
        ),
        'vi',
      );
      await repo.deleteWord('run');
      await repo.postReviews(const []);
      expect((await repo.postActivity(0, const {})).current, 0);
      await repo.updateSettings(const {});
      await repo.sendEvents('b', const []);
      await repo.mergeGuest('t');
      await repo.saveVideo('a', true);
      await repo.saveClip('k1', true);
      await repo.registerPushToken('t', deviceId: 'd', platform: 'web', utcOffsetMin: 0);
      await repo.deletePushToken('d');
      expect(snap.paths, isEmpty, reason: 'nothing goes over the network');
    });

    test('dictation: sources from recent videos; the day is always Free and fresh', () async {
      final (repo, _, _) = await _repo({
        'progress': _progress({
          'a': [30, 100, 2],
          'gone': [30, 100, 3],
          'b': [5, 100, 4], // barely watched
        }),
      });
      expect((await repo.dictationSources()).map((v) => v.id), ['a']);
      final day = await repo.dictationToday('2026-12-18');
      expect(day.used, 0);
      expect(day.premium, isFalse);
      expect((await repo.dictationDone('2026-12-18', 'k', 1, 1)).used, 0);
    });

    test('explain: offline is a network failure and is retried next time', () async {
      final (repo, _, snap) = await _repo();
      snap.explainOffline = true;
      await expectLater(
        repo.explain(videoId: 'a', cue: 0, lang: 'vi', idempotencyKey: 'k'),
        throwsA(isA<ExplainException>().having((e) => e.failure, 'failure', ExplainFailure.network)),
      );
      snap.explainOffline = false;
      snap.explain = {
        'items': [
          {
            'i': 0,
            's': 0,
            'en': 'Hi',
            'answer': {'summary': 'A greeting'},
          },
        ],
      };
      final r = await repo.explain(videoId: 'a', cue: 0, lang: 'vi', idempotencyKey: 'k');
      expect(r.sentence, 'Hi');
      expect(r.translation, 'Chào');
    });

    test('notification settings are kept on the device', () async {
      final (repo, _, _) = await _repo();
      expect((await repo.notificationSettings()).enabled, isTrue);
      await repo.updateNotificationSettings(const NotificationSettings(enabled: false, activeStartMin: 60));
      final s = await repo.notificationSettings();
      expect(s.enabled, isFalse);
      expect(s.activeStartMin, 60);
    });
  });

  group('profile pages', () {
    test('saved videos come from the device list; later pages are empty', () async {
      final (repo, _, _) = await _repo({
        'saved_videos_sync': jsonEncode({
          'items': [
            {..._video('a', 'UC1'), 'at': '2026-12-01T00:00:00Z'},
          ],
        }),
      });
      final p = await repo.savedVideos();
      expect(p.items.single.video.id, 'a');
      expect(p.total, 1);
      expect((await repo.savedVideos(cursor: 'x')).items, isEmpty);
      final (empty, _, _) = await _repo();
      expect((await empty.savedVideos()).items, isEmpty);
    });

    test('history: newest first, without videos gone from the snapshot', () async {
      final (repo, _, _) = await _repo({
        'progress': _progress({
          'a': [10, 100, 1000],
          'gone': [10, 100, 3000],
          'b': [10, 100, 2000],
        }),
      });
      final h = await repo.watchHistory();
      expect(h.items.map((v) => v.video.id), ['b', 'a']);
      expect(h.items.first.at, DateTime.fromMillisecondsSinceEpoch(2000));
      expect((await repo.watchHistory(cursor: 'x')).items, isEmpty);
      expect(await repo.watchTime(7, 0), isEmpty);
    });

    test('channel clips: newest video first, then by start; follow and save state from the device', () async {
      final (repo, _, _) = await _repo({
        'follows': ['UC1'],
        'saved_clips': jsonEncode([
          Clip.fromJson(_clip('k2', 'a', 5).cast<String, dynamic>()).toJson(),
        ]),
      });
      final p = await repo.channelClips('UC1');
      expect(p.items.map((c) => c.id), ['k3', 'k4', 'k2', 'k1']);
      expect(p.items.every((c) => c.following), isTrue);
      expect([for (final c in p.items) c.saved], [false, false, true, false]);
      expect((await repo.channelClips('UC1', cursor: 'x')).items, isEmpty);
    });
  });

  group('premium in the preview', () {
    test('no devices to claim or remove', () async {
      final (repo, _, _) = await _repo();
      expect((await repo.claimDevice()).isPremium, isFalse);
      await expectLater(repo.removeDevice('d'), throwsA(isA<NotFoundException>()));
    });

    test('stats need Premium', () async {
      final (repo, _, _) = await _repo();
      await expectLater(repo.stats(7, 0), throwsA(isA<PremiumRequiredException>()));
    });

    test('debug Premium: stats from the device streak and saved words', () async {
      final learned = SavedWord(
        word: 'run',
        entry: const DictEntry(lemma: 'run', ipaUs: '', ipaUk: '', pos: '', meaning: '', definition: '', tip: ''),
        sentence: '',
        videoId: 'a',
        at: 0,
        savedAt: DateTime(2026, 12, 18, 9),
        card: FsrsCard(state: CardState.review, stability: 30, due: DateTime.utc(2027), lastReview: DateTime.utc(2026, 12, 1)),
      );
      final young = SavedWord(
        word: 'walk',
        entry: const DictEntry(lemma: 'walk', ipaUs: '', ipaUk: '', pos: '', meaning: '', definition: '', tip: ''),
        sentence: '',
        videoId: 'a',
        at: 0,
        savedAt: DateTime(2026, 12, 17, 9),
      );
      final (repo, _, _) = await _repo({
        'settings': jsonEncode({'dev_premium': true}),
        'streak': jsonEncode({
          'totals': {
            '2026-12-18': [120, 3, 1],
            '2026-12-17': [60, 1, 0],
            '2026-12-01': [999, 9, 9], // outside the window
          },
        }),
        'saved_words': jsonEncode([learned.toJson(), young.toJson()]),
      });
      final s = await repo.stats(3, 0);
      expect(s.days.map((d) => d.day), [DateTime(2026, 12, 16), DateTime(2026, 12, 17), DateTime(2026, 12, 18)]);
      expect(s.days.map((d) => d.watchSec), [0, 60, 120]);
      expect(s.days.map((d) => d.saved), [0, 1, 1]);
      expect(s.watchSec, 180);
      expect(s.reviews, 4);
      expect(s.wordsSaved, 2);
      expect(s.wordsLearned, 1);
      expect(s.accuracyKnown, isFalse);
    });
  });

  group('community (static preview)', () {
    test('the themed playlist lists the pack videos found in the snapshot, in order', () async {
      final (repo, _, snap) = await _repo();
      snap.files['theme.json'] = {
        'packs': [
          {'id': 'other', 'playlist': {'video_ids': ['a']}},
          {
            'id': 'tet',
            'playlist': {
              'video_ids': ['c', 'gone', 'a'],
            },
          },
        ],
      };
      final list = await repo.seasonalPlaylist('tet');
      expect(list.map((v) => v.id), ['c', 'a']); // 'gone' is not in this snapshot
      expect(await repo.seasonalPlaylist('missing'), isEmpty);
    });

    test('a theme.json that is not an object gives an empty playlist', () async {
      final (repo, _, snap) = await _repo();
      snap.files['theme.json'] = ['tet'];
      expect(await repo.seasonalPlaylist('tet'), isEmpty);
    });

    test('the channel vote is a read-only sample in the current Vietnam week', () async {
      final (repo, _, snap) = await _repo();
      snap.files['channel_vote.json'] = {'can_vote': true, 'votes_left': 2, 'week_start': '2000-01-01T00:00:00Z'};
      final board = await repo.channelVote();
      expect(board.canVote, isFalse, reason: 'read-only in the preview');
      expect(board.readOnly, isTrue);
      expect(board.votesLeft, 2);
      final vn = board.weekStart.toUtc().add(const Duration(hours: 7));
      expect(vn.weekday, DateTime.monday);
      expect((vn.hour, vn.minute), (0, 0));
      expect(board.endsAt.difference(board.weekStart), const Duration(days: 7));
      final nowVn = DateTime.now().toUtc().add(const Duration(hours: 7));
      expect(nowVn.difference(vn).inDays, inInclusiveRange(0, 6));
    });

    test('suggesting and voting explain that they work in the app; reports are dropped', () async {
      final (repo, _, snap) = await _repo();
      await expectLater(repo.suggestChannel('@x'), throwsA(isA<ChannelVoteException>().having((e) => e.code, 'code', 'static')));
      await expectLater(repo.voteChannel(1, true), throwsA(isA<ChannelVoteException>()));
      final before = snap.paths.length;
      await repo.reportUnavailable('a', UnavailableReason.removed);
      expect(snap.paths.length, before, reason: 'no request');
    });
  });
}
