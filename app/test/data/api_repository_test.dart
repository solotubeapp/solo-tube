import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/data/api_repository.dart';
import 'package:solo_tube/data/repository.dart';
import 'package:solo_tube/models/clip.dart';
import 'package:solo_tube/models/community_models.dart';
import 'package:solo_tube/models/discover_models.dart';
import 'package:solo_tube/models/explain_dictation.dart';
import 'package:solo_tube/models/learning.dart';
import 'package:solo_tube/models/models.dart';

import '../support/fake_server.dart';
import '../support/fakes.dart';

Map<String, Object> video(String id, {String title = 'A video'}) => {
  'id': id,
  'title': title,
  'duration_sec': 300,
  'level': 4.5,
  'topic_ids': [1],
  'channel': {'id': 'UC1', 'title': 'Chan'},
};

Map<String, Object> clipJson(String id) => {'id': id, 'video_id': 'v1', 'start_sec': 1, 'end_sec': 9, 'first_cue': 0, 'last_cue': 2, 'video': video('v1')};

const entry = DictEntry(lemma: 'Run', ipaUs: '', ipaUk: '', pos: 'verb', meaning: 'chạy', definition: 'move fast', tip: '');

/// Like Firebase: a forced refresh renews the cached token, which later calls return.
class _RefreshingAuth extends FakeAuth {
  int refreshes = 0;
  String? refreshed = 'fresh';
  String? _cached = 'stale';
  @override
  Future<String?> idToken({bool forceRefresh = false}) async {
    if (forceRefresh) {
      refreshes++;
      final r = refreshed;
      if (r != null) _cached = r;
      return r;
    }
    return _cached;
  }
}

void main() {
  group('auth header and the 401 retry', () {
    test('a 401 refreshes the token once and retries with it', () async {
      final auth = _RefreshingAuth();
      final sent = <Object?>[];
      final (repo, _) = fakeApi({
        'GET /v1/me': (RequestOptions o) {
          sent.add(o.headers['Authorization']);
          return o.headers['Authorization'] == 'Bearer fresh' ? (200, {'id': 'u1'}) : (401, apiError('unauthorized'));
        },
      }, auth: auth);
      final me = await repo.me();
      expect(me.id, 'u1');
      expect(auth.refreshes, 1);
      expect(sent, ['Bearer stale', 'Bearer fresh']);
    });

    test('a retry that fails again is not retried a second time', () async {
      final auth = _RefreshingAuth();
      final (repo, server) = fakeApi({'GET /v1/me': (401, apiError('unauthorized'))}, auth: auth);
      await expectLater(repo.me(), throwsA(isA<DioException>().having((e) => e.response?.statusCode, 'status', 401)));
      expect(auth.refreshes, 1);
      expect(server.requests, hasLength(2));
    });

    test('no fresh token: the 401 is passed on without a retry', () async {
      final auth = _RefreshingAuth()..refreshed = null;
      final (repo, server) = fakeApi({'GET /v1/me': (401, apiError('unauthorized'))}, auth: auth);
      await expectLater(repo.me(), throwsA(isA<DioException>()));
      expect(server.requests, hasLength(1));
    });

    test('the default client points at the API base and exposes its Dio', () {
      final repo = ApiRepository(FakeAuth());
      expect(repo.http.options.baseUrl, isNotEmpty);
      expect(repo.http.options.connectTimeout, const Duration(seconds: 10));
      expect(repo.syncsLearnerState, isTrue);
    });
  });

  group('profile and feed', () {
    test('updateProfile sends only the fields given', () async {
      final (repo, server) = fakeApi({
        'PATCH /v1/me': (200, {'id': 'u1', 'native_lang': 'ja', 'level': 3, 'onboarded_at': '2026-01-01T00:00:00Z'}),
      });
      final p = await repo.updateProfile(nativeLang: 'ja', onboarded: true);
      expect(server.last.data, {'native_lang': 'ja', 'onboarded': true});
      expect(p.nativeLang, 'ja');
      expect(p.onboarded, isTrue);

      await repo.updateProfile(level: 6, topics: [1, 2]);
      expect(server.last.data, {
        'level': 6.0,
        'topics': [1, 2],
      });
    });

    test('feed pages parse cards and the cursor; the cursor is sent only when given', () async {
      final (repo, server) = fakeApi({
        'GET /v1/feed/for_you': (RequestOptions o) => (
          200,
          {
            'items': [video('a'), video('b')],
            'next_cursor': o.queryParameters['cursor'] == null ? 'c2' : null,
          },
        ),
      });
      final p1 = await repo.feed(FeedTab.forYou);
      expect(p1.items.map((v) => v.id), ['a', 'b']);
      expect(p1.nextCursor, 'c2');
      expect(server.last.queryParameters, isEmpty);
      final p2 = await repo.feed(FeedTab.forYou, cursor: 'c2');
      expect(server.last.queryParameters, {'cursor': 'c2'});
      expect(p2.nextCursor, isNull);
    });

    test('a feed with no items field is empty', () async {
      final (repo, _) = fakeApi({});
      final p = await repo.feed(FeedTab.trending);
      expect(p.items, isEmpty);
      expect(p.nextCursor, isNull);
    });

    test('continueWatching: the item, or null when there is none', () async {
      final (repo, _) = fakeApi({
        'GET /v1/continue': (200, {'item': video('c', title: 'Half way')}),
      });
      expect((await repo.continueWatching())?.title, 'Half way');
      final (empty, _) = fakeApi({
        'GET /v1/continue': (200, {'item': null}),
      });
      expect(await empty.continueWatching(), isNull);
    });

    test('video, related and subtitles', () async {
      final (repo, server) = fakeApi({
        'GET /v1/videos/v1': (200, {...video('v1'), 'description': 'Desc', 'following': true}),
        'GET /v1/videos/v1/related': (
          200,
          {
            'items': [video('r1')],
          },
        ),
        'GET /v1/videos/v1/subtitles': (
          200,
          {
            'cues': [
              {'i': 0, 's': 0.5, 'e': 2.0, 'en': 'Hello', 'tr': 'Xin chào'},
            ],
          },
        ),
      });
      final d = await repo.video('v1');
      expect(d.description, 'Desc');
      expect(d.following, isTrue);
      expect((await repo.related('v1')).single.id, 'r1');
      final cues = await repo.subtitles('v1', 'vi');
      expect(server.last.queryParameters, {'lang': 'vi'});
      expect(cues.single.en, 'Hello');
      expect(cues.single.tr, 'Xin chào');
    });

    test('a 404 becomes NotFoundException; other errors pass through', () async {
      final (repo, _) = fakeApi({
        'GET /v1/videos/gone': (404, apiError('not_found')),
        'GET /v1/videos/boom': (500, apiError('internal')),
      });
      await expectLater(repo.video('gone'), throwsA(isA<NotFoundException>()));
      await expectLater(repo.video('boom'), throwsA(isA<DioException>()));
    });

    test('an empty body reads as an empty object', () async {
      final (repo, _) = fakeApi({'GET /v1/me': (200, null)});
      final p = await repo.me();
      expect(p.id, '');
      expect(p.nativeLang, 'vi');
    });
  });

  group('progress, follow, dictionary, events', () {
    test('saveProgress marks 90% as completed and reports only a positive watched delta', () async {
      final watched = <double>[];
      final (repo, server) = fakeApi({}, onWatched: watched.add);
      await repo.saveProgress('v1', 95, 100, watchedDelta: 12.5);
      final body = server.last.data as Map;
      expect(server.last.method, 'PUT');
      expect(server.last.path, '/v1/videos/v1/progress');
      expect(body['completed'], isTrue);
      expect(body['watched_delta_sec'], 12.5);
      expect(body['tz_offset'], DateTime.now().timeZoneOffset.inMinutes);
      expect(watched, [12.5]);

      await repo.saveProgress('v1', 10, 100);
      expect((server.last.data as Map)['completed'], isFalse);
      // A zero-length video is never "completed".
      await repo.saveProgress('v1', 10, 0);
      expect((server.last.data as Map)['completed'], isFalse);
      expect(watched, [12.5]);
    });

    test('a failed progress save does not count the watched seconds', () async {
      final watched = <double>[];
      final (repo, _) = fakeApi({'PUT /v1/videos/v1/progress': (500, null)}, onWatched: watched.add);
      await expectLater(repo.saveProgress('v1', 1, 100, watchedDelta: 30), throwsA(isA<DioException>()));
      expect(watched, isEmpty);
    });

    test('setFollow uses PUT/DELETE and tells listeners', () async {
      final (repo, server) = fakeApi({});
      final changes = <(String, bool)>[];
      final sub = repo.followChanges.listen(changes.add);
      await repo.setFollow('UC1', true);
      expect(server.last.method, 'PUT');
      await repo.setFollow('UC1', false);
      expect(server.last.method, 'DELETE');
      expect(server.last.path, '/v1/channels/UC1/follow');
      await Future<void>.delayed(Duration.zero);
      expect(changes, [('UC1', true), ('UC1', false)]);
      await sub.cancel();
    });

    test('lookup encodes the word and asks for audio only when told', () async {
      final (repo, server) = fakeApi({
        'GET /v1/dictionary/ice%20cream': (200, {'lemma': 'ice cream', 'meaning': 'kem'}),
      });
      final e = await repo.lookup('ice cream', 'vi');
      expect(e.meaning, 'kem');
      expect(server.last.queryParameters['src'], 'ref');
      expect(server.last.queryParameters['lang'], 'vi');
      await repo.lookup('ice cream', 'vi', audioOnly: true);
      expect(server.last.queryParameters['src'], 'audio');
    });

    test('events, guest merge and settings are posted as given', () async {
      final (repo, server) = fakeApi({});
      await repo.sendEvents('b1', [
        {'type': 'x'},
      ]);
      expect(server.last.data, {
        'batch_id': 'b1',
        'events': [
          {'type': 'x'},
        ],
      });
      await repo.mergeGuest('g-tok');
      expect(server.last.path, '/v1/me/merge');
      expect(server.last.data, {'guest_token': 'g-tok'});
      await repo.updateSettings({'theme': 'dark'});
      expect(server.last.method, 'PATCH');
      expect(server.last.path, '/v1/me/settings');
    });
  });

  group('account deletion', () {
    test('sends the Apple code when given, nothing otherwise', () async {
      final (repo, server) = fakeApi({'DELETE /v1/me': (204, null)});
      await repo.deleteAccount();
      expect(server.last.data, isNull);
      await repo.deleteAccount(appleAuthorizationCode: 'code');
      expect(server.last.data, {'apple_authorization_code': 'code'});
    });

    test('named failures map to AccountDeletionFailure; others pass through', () async {
      for (final (status, code, f) in [
        (409, 'apple_reauth_required', AccountDeletionFailure.appleReauthRequired),
        (400, 'apple_code_invalid', AccountDeletionFailure.appleCodeInvalid),
        (502, 'apple_revoke_failed', AccountDeletionFailure.appleRevokeFailed),
        (500, 'delete_failed', AccountDeletionFailure.deleteFailed),
        (502, 'auth_delete_failed', AccountDeletionFailure.signInDeleteFailed),
      ]) {
        final (repo, _) = fakeApi({'DELETE /v1/me': (status, apiError(code))});
        await expectLater(repo.deleteAccount(), throwsA(isA<AccountDeletionException>().having((e) => e.failure, 'failure', f)));
      }
      // The right code with the wrong status is not trusted.
      final (repo, _) = fakeApi({'DELETE /v1/me': (500, apiError('apple_reauth_required'))});
      await expectLater(repo.deleteAccount(), throwsA(isA<DioException>()));
    });
  });

  group('words, reviews, streak', () {
    test('wordsSince sends the cursor and parses the delta', () async {
      final (repo, server) = fakeApi({
        'GET /v1/words': (200, {'items': <Object>[], 'cursor': 42, 'has_more': true, 'limit': 50, 'count': 7}),
      });
      final d = await repo.wordsSince('10');
      expect(server.last.queryParameters, {'since': '10'});
      expect(d.cursor, '42');
      expect(d.hasMore, isTrue);
      expect(d.limit, 50);
      expect(d.count, 7);
    });

    test('putWord trims long fields, keys by lemma and flags legacy words', () async {
      final (repo, server) = fakeApi({});
      final w = SavedWord(word: 'r' * 80, entry: entry, sentence: 's' * 1200, videoId: 'v1', at: 3.5, savedAt: DateTime.utc(2026, 1, 2));
      await repo.putWord(w, 'vi', legacy: true);
      final body = server.last.data as Map;
      expect(server.last.path, '/v1/words/run');
      expect((body['word'] as String).length, 64);
      expect((body['sentence'] as String).length, 1000);
      expect(body['legacy'], isTrue);
      expect(body['saved_at'], '2026-01-02T00:00:00.000Z');

      final short = SavedWord(word: 'run', entry: entry, sentence: 'I run.', videoId: 'v1', at: 0, savedAt: DateTime.utc(2026));
      await repo.putWord(short, 'vi');
      final b2 = server.last.data as Map;
      expect(b2['word'], 'run');
      expect(b2['sentence'], 'I run.');
      expect(b2.containsKey('legacy'), isFalse);
    });

    test('putWord: a 403 word_limit is WordLimitException; other 403s pass through', () async {
      final w = SavedWord(word: 'run', entry: entry, sentence: '', videoId: 'v1', at: 0, savedAt: DateTime.utc(2026));
      final (full, _) = fakeApi({'PUT /v1/words/run': (403, apiError('word_limit'))});
      await expectLater(full.putWord(w, 'vi'), throwsA(isA<WordLimitException>()));
      final (other, _) = fakeApi({'PUT /v1/words/run': (403, apiError('forbidden'))});
      await expectLater(other.putWord(w, 'vi'), throwsA(isA<DioException>()));
    });

    test('deleteWord encodes the lemma; reviews are posted in a list', () async {
      final (repo, server) = fakeApi({});
      await repo.deleteWord('ice cream');
      expect(server.last.method, 'DELETE');
      expect(server.last.uri.path, '/v1/words/ice%20cream');
      await repo.postReviews([
        {'lemma': 'run', 'rating': 3},
      ]);
      expect(server.last.data, {
        'reviews': [
          {'lemma': 'run', 'rating': 3},
        ],
      });
    });

    test('postActivity sends day totals and parses the streak', () async {
      final (repo, server) = fakeApi({
        'POST /v1/streak/activity': (
          200,
          {
            'current': 4,
            'best': 9,
            'days': ['2026-12-18'],
          },
        ),
      });
      final s = await repo.postActivity(420, {'2026-12-18': const ActivityTotals(watchSec: 90, reviews: 2, dictation: 1)});
      expect(server.last.data, {
        'tz_offset': 420,
        'days': [
          {'day': '2026-12-18', 'watch_sec': 90, 'reviews': 2, 'dictation': 1},
        ],
      });
      expect(s.current, 4);
      expect(s.best, 9);
      expect(s.days, ['2026-12-18']);

      final (empty, _) = fakeApi({'POST /v1/streak/activity': (200, null)});
      expect((await empty.postActivity(0, const {})).current, 0);
    });
  });

  group('dictation and AI explain', () {
    test('dictation sources, and a 403 with today\'s count is DictationLimitException', () async {
      final (repo, server) = fakeApi({
        'GET /v1/dictation/sources': (
          200,
          {
            'items': [video('d1')],
          },
        ),
        'POST /v1/dictation/done': (
          403,
          {
            'today': {'day': '2026-12-19', 'used': 5, 'limit': 5},
            ...apiError('dictation_limit'),
          },
        ),
      });
      expect((await repo.dictationSources()).single.id, 'd1');
      await expectLater(
        repo.dictationDone('2026-12-19', 'k', 3, 4),
        throwsA(isA<DictationLimitException>().having((e) => e.day.used, 'used', 5)),
      );
      expect((server.last.data as Map)['tz_offset'], DateTime.now().timeZoneOffset.inMinutes);
    });

    test('dictationDone: other errors pass through', () async {
      final (repo, _) = fakeApi({'POST /v1/dictation/done': (403, apiError('forbidden'))});
      await expectLater(repo.dictationDone('d', 'k', 1, 1), throwsA(isA<DioException>()));
    });

    test('explain quota, explain body and follow-up', () async {
      final (repo, server) = fakeApi({
        'GET /v1/explain/quota': (200, {'premium': false, 'free_limit': 3, 'free_used': 1}),
        'POST /v1/explain': (200, {'id': 'e1', 'video_id': 'v1', 'cue': 4}),
        'POST /v1/explain/e1/followup': (200, {'id': 'e1'}),
      });
      final q = await repo.explainQuota();
      expect(q.freeLimit, 3);
      expect(q.freeUsed, 1);

      final r = await repo.explain(videoId: 'v1', cue: 4, at: 12, lang: 'vi', idempotencyKey: 'k1');
      expect(r.id, 'e1');
      // A cue wins over a time; no focus means no focus field.
      expect(server.last.data, {'video_id': 'v1', 'cue': 4, 'lang': 'vi', 'idempotency_key': 'k1'});
      expect(server.last.receiveTimeout, const Duration(seconds: 45));

      await repo.explain(videoId: 'v1', at: 12.5, focus: 'run', lang: 'vi', idempotencyKey: 'k2');
      expect(server.last.data, {'video_id': 'v1', 'at': 12.5, 'focus': 'run', 'lang': 'vi', 'idempotency_key': 'k2'});

      await repo.explainFollowup('e1', 'Why?', 'k3');
      expect(server.last.data, {'question': 'Why?', 'idempotency_key': 'k3'});
      await repo.explainFollowup('e1', 'Why?', 'k4', focus: 'run');
      expect((server.last.data as Map)['focus'], 'run');
    });

    test('explain errors become ExplainException with the mapped failure', () async {
      for (final (status, code, f) in [
        (401, 'sign_in_required', ExplainFailure.signInRequired),
        (403, 'explain_limit', ExplainFailure.limit),
        (403, 'followup_limit', ExplainFailure.followupLimit),
        (429, 'explain_daily_cap', ExplainFailure.dailyCap),
        (404, 'not_found', ExplainFailure.notFound),
        (404, 'other', ExplainFailure.notFound),
        (503, 'llm_down', ExplainFailure.unavailable),
      ]) {
        final (repo, _) = fakeApi({'POST /v1/explain': (status, apiError(code))});
        await expectLater(
          repo.explain(videoId: 'v', lang: 'vi', idempotencyKey: 'k'),
          throwsA(isA<ExplainException>().having((e) => e.failure, 'failure for $code', f)),
        );
      }
    });

    test('explainFailureOf: no response is a network failure', () {
      expect(explainFailureOf(DioException(requestOptions: RequestOptions(path: '/'))), ExplainFailure.network);
    });
  });

  group('clips', () {
    test('feed, saved list and a single clip', () async {
      final (repo, server) = fakeApi({
        'GET /v1/clips/feed/following': (
          200,
          {
            'items': [clipJson('c1')],
            'next_cursor': 'n',
            'request_id': 'r1',
          },
        ),
        'GET /v1/clips/saved': (
          200,
          {
            'items': [clipJson('c2')],
          },
        ),
        'GET /v1/clips/a%2Fb': (200, clipJson('a/b')),
      });
      final p = await repo.clipsFeed(ClipTab.following, cursor: 'x');
      expect(server.last.queryParameters, {'cursor': 'x'});
      expect(p.items.single.id, 'c1');
      expect(p.nextCursor, 'n');
      expect(p.requestId, 'r1');
      expect((await repo.savedClips()).items.single.id, 'c2');
      expect((await repo.clip('a/b')).id, 'a/b');
    });

    test('saveClip: PUT/DELETE; a vanished clip is NotFoundException', () async {
      final (repo, server) = fakeApi({'DELETE /v1/clips/gone/save': (404, null), 'PUT /v1/clips/bad/save': (500, null)});
      await repo.saveClip('c1', true);
      expect(server.last.method, 'PUT');
      await repo.saveClip('c1', false);
      expect(server.last.method, 'DELETE');
      await expectLater(repo.saveClip('gone', false), throwsA(isA<NotFoundException>()));
      await expectLater(repo.saveClip('bad', true), throwsA(isA<DioException>()));
    });
  });

  group('search, channels, notifications (discover)', () {
    test('search maps each filter to the API type, level and topic', () async {
      final (repo, server) = fakeApi({
        'GET /v1/search': (
          200,
          {
            'videos': [video('s1')],
            'channels': [
              {'id': 'UC2', 'title': 'Two'},
            ],
            'next_cursor': 'n2',
            'match': 'any',
          },
        ),
      });
      final r = await repo.search('cats');
      expect(server.last.queryParameters, {'q': 'cats', 'type': 'all'});
      expect(r.videos.single.id, 's1');
      expect(r.channels.single.title, 'Two');
      expect(r.nextCursor, 'n2');
      expect(r.matchedAnyWord, isTrue);

      await repo.search('cats', filter: SearchFilter.myLevel, topic: 3, cursor: 'c');
      expect(server.last.queryParameters, {'q': 'cats', 'type': 'videos', 'level': 'mine', 'topic': '3', 'cursor': 'c'});
      await repo.search('cats', filter: SearchFilter.videos);
      expect(server.last.queryParameters['type'], 'videos');
      await repo.search('cats', filter: SearchFilter.channels);
      expect(server.last.queryParameters['type'], 'channels');
    });

    test('a search with every word matched says so', () async {
      final (repo, _) = fakeApi({
        'GET /v1/search': (200, {'match': 'all'}),
      });
      final r = await repo.search('x');
      expect(r.matchedAnyWord, isFalse);
      expect(r.videos, isEmpty);
      expect(r.channels, isEmpty);
    });

    test('suggestions, channel, channel videos, following', () async {
      final (repo, server) = fakeApi({
        'GET /v1/search/suggest': (
          200,
          {
            'suggestions': [
              {'kind': 'channel', 'id': 'UC1', 'text': 'Chan'},
            ],
          },
        ),
        'GET /v1/channels/UC1': (200, {'id': 'UC1', 'title': 'Chan', 'subscriber_count': 10}),
        'GET /v1/channels/UC1/videos': (
          200,
          {
            'items': [video('cv')],
            'next_cursor': 'cc',
          },
        ),
        'GET /v1/me/following': (
          200,
          {
            'items': [
              {'id': 'UC1'},
              {'id': 'UC2'},
            ],
          },
        ),
      });
      final s = await repo.suggest('ch');
      expect(s.single.kind, 'channel');
      expect((await repo.channel('UC1')).subscriberCount, 10);
      final page = await repo.channelVideos('UC1', sort: ChannelSort.easiest, cursor: 'c0');
      expect(server.last.queryParameters, {'sort': 'easiest', 'cursor': 'c0'});
      expect(page.items.single.id, 'cv');
      expect(page.nextCursor, 'cc');
      expect((await repo.followedChannels()).map((c) => c.id), ['UC1', 'UC2']);
    });

    test('mute uses PUT/DELETE', () async {
      final (repo, server) = fakeApi({});
      await repo.setChannelMuted('UC1', true);
      expect('${server.last.method} ${server.last.path}', 'PUT /v1/channels/UC1/mute');
      await repo.setChannelMuted('UC1', false);
      expect('${server.last.method} ${server.last.path}', 'DELETE /v1/channels/UC1/mute');
    });

    test('inbox, unread count and marking read', () async {
      final (repo, server) = fakeApi({
        'GET /v1/notifications': (
          200,
          {
            'items': [
              {'id': 7, 'kind': 'new_video', 'read': false, 'video': video('nv')},
            ],
            'next_cursor': 'nc',
            'unread_count': 3,
          },
        ),
        'GET /v1/notifications/unread-count': (200, {'unread_count': 5}),
      });
      final inbox = await repo.notifications(cursor: 'z');
      expect(server.last.queryParameters, {'cursor': 'z'});
      expect(inbox.items.single.id, '7');
      expect(inbox.items.single.video?.id, 'nv');
      expect(inbox.nextCursor, 'nc');
      expect(inbox.unreadCount, 3);
      expect(await repo.unreadNotifications(), 5);

      await repo.markNotificationsRead(ids: ['1', 'x']);
      expect(server.last.data, {
        'ids': [1, 0],
      });
      await repo.markNotificationsRead(all: true);
      expect(server.last.data, {'all': true});
    });

    test('missing counts read as zero', () async {
      final (repo, _) = fakeApi({});
      expect(await repo.unreadNotifications(), 0);
      expect((await repo.notifications()).unreadCount, 0);
    });

    test('notification settings round trip with the UTC offset', () async {
      final (repo, server) = fakeApi({
        'GET /v1/me/notification-settings': (200, {'enabled': false, 'active_start_min': 420, 'active_end_min': 1200}),
        'PATCH /v1/me/notification-settings': (RequestOptions o) => (200, o.data),
      });
      final s = await repo.notificationSettings();
      expect(s.enabled, isFalse);
      expect(s.hoursLabel, '7:00–20:00');
      final updated = await repo.updateNotificationSettings(s.copyWith(enabled: true));
      expect((server.last.data as Map)['utc_offset_min'], DateTime.now().timeZoneOffset.inMinutes);
      expect(updated.enabled, isTrue);
      expect(updated.activeStartMin, 420);

      final (empty, _) = fakeApi({'PATCH /v1/me/notification-settings': (200, null)});
      expect((await empty.updateNotificationSettings(const NotificationSettings())).enabled, isTrue);
    });

    test('push tokens are sent with the device header', () async {
      final (repo, server) = fakeApi({});
      await repo.registerPushToken('tok', deviceId: 'd1', platform: 'android', utcOffsetMin: 60);
      expect(server.last.method, 'PUT');
      expect(server.last.headers['X-Device-Id'], 'd1');
      expect(server.last.data, {'token': 'tok', 'platform': 'android', 'utc_offset_min': 60});
      await repo.deletePushToken('d1');
      expect(server.last.method, 'DELETE');
      expect(server.last.headers['X-Device-Id'], 'd1');
    });
  });

  group('community: seasonal playlist, channel vote, unavailable reports', () {
    test('playlist and board', () async {
      final (repo, _) = fakeApi({
        'GET /v1/config/theme/tet/playlist': (
          200,
          {
            'items': [video('p1')],
          },
        ),
        'GET /v1/channel-vote': (200, {'weekly_limit': 5, 'votes_left': 2, 'can_vote': true}),
      });
      expect((await repo.seasonalPlaylist('tet')).single.id, 'p1');
      final b = await repo.channelVote();
      expect(b.weeklyLimit, 5);
      expect(b.votesLeft, 2);
      expect(b.canVote, isTrue);
    });

    test('suggestChannel parses the suggestion and whether it existed', () async {
      final (repo, server) = fakeApi({
        'POST /v1/channel-vote/suggestions': (
          200,
          {
            'suggestion': {'id': 9, 'title': 'New'},
            'existing': true,
          },
        ),
      });
      final r = await repo.suggestChannel('@new');
      expect(server.last.data, {'input': '@new'});
      expect(r.suggestion.id, 9);
      expect(r.existing, isTrue);
    });

    test('votes use PUT/DELETE and parse the tally', () async {
      final (repo, server) = fakeApi({
        'PUT /v1/channel-vote/suggestions/9/vote': (200, {'votes': 4, 'votes_left': 1, 'voted': true}),
        'DELETE /v1/channel-vote/suggestions/9/vote': (200, null),
      });
      final v = await repo.voteChannel(9, true);
      expect(v.votes, 4);
      expect(v.voted, isTrue);
      final u = await repo.voteChannel(9, false);
      expect(server.last.method, 'DELETE');
      expect(u.voted, isFalse);
      expect(u.votes, 0);
    });

    test('vote errors carry the server\'s code and message', () async {
      final (repo, _) = fakeApi({
        'POST /v1/channel-vote/suggestions': (400, apiError('not_english', 'That channel is not in English.')),
        'PUT /v1/channel-vote/suggestions/1/vote': (403, apiError('vote_limit')),
        'PUT /v1/channel-vote/suggestions/2/vote': (429, null),
        'PUT /v1/channel-vote/suggestions/3/vote': (500, null),
      });
      await expectLater(
        repo.suggestChannel('x'),
        throwsA(isA<ChannelVoteException>().having((e) => e.code, 'code', 'not_english').having((e) => e.message, 'message', 'That channel is not in English.')),
      );
      // No message from the server: a generic one.
      await expectLater(repo.voteChannel(1, true), throwsA(isA<ChannelVoteException>().having((e) => e.message, 'message', "Couldn't send. Please try again.")));
      await expectLater(repo.voteChannel(2, true), throwsA(isA<ChannelVoteException>().having((e) => e.code, 'code', 'rate_limited')));
      await expectLater(repo.voteChannel(3, true), throwsA(isA<DioException>()));
    });

    test('reportUnavailable posts the reason and never throws', () async {
      final (repo, server) = fakeApi({'POST /v1/videos/bad/unavailable': (500, null)});
      await repo.reportUnavailable('v1', UnavailableReason.embedDisabled);
      expect(server.last.data, {'reason': 'embed_disabled'});
      await repo.reportUnavailable('bad', UnavailableReason.removed);
      expect(server.last.path, '/v1/videos/bad/unavailable');
    });
  });
}
