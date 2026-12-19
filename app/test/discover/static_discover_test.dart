import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/data/static_repository.dart';
import 'package:solo_tube/models/discover_models.dart';

import 'fakes.dart';

const cityId = 'UCcitycitycitycitycityci';
const foodId = 'UCfoodfoodfoodfoodfoodfo';

Map<String, Object?> video(
  String id,
  String title,
  String channelId,
  String channelTitle, {
  String description = '',
  double level = 5,
  String published = '2026-12-01T10:00:00Z',
  double popularity = 0.5,
  List<int> topics = const [1],
}) => {
  'id': id,
  'title': title,
  'thumbnail_url': '',
  'duration_sec': 420,
  'published_at': published,
  'level': level,
  'topic_ids': topics,
  'topic_weights': {for (final t in topics) '$t': 1.0},
  'popularity': popularity,
  'description': description,
  'channel': {'id': channelId, 'title': channelTitle, 'thumbnail_url': ''},
};

final catalog = {
  'videos': [
    video('city0000001', 'A walk through old Hanoi', cityId, 'City Diaries', level: 5, published: '2026-12-10T10:00:00Z'),
    video('city0000002', 'Night markets', cityId, 'City Diaries', description: 'Street food and walking tours in Hanoi', published: '2026-12-08T10:00:00Z'),
    video('city0000003', 'Trains of Japan', cityId, 'City Diaries', level: 6, published: '2026-12-05T10:00:00Z', topics: [4]),
    video('city0000004', 'Café culture', cityId, 'City Diaries', level: 4, published: '2026-11-01T10:00:00Z'),
    video('food0000001', 'Cooking pho at home', foodId, 'Food Lab', level: 8.5, published: '2026-12-09T10:00:00Z'),
    video('food0000002', 'Bread basics', foodId, 'Food Lab', level: 3, published: '2026-12-01T10:00:00Z'),
  ],
};

final subs = {
  'city0000003': {
    'cues': [
      {'start': 0, 'end': 2, 'en': 'The shinkansen is fast.', 'tr': ''},
    ],
  },
};

/// Serves the fixture snapshot instead of the network.
class _Snapshot implements HttpClientAdapter {
  final paths = <String>[];

  /// Subtitle requests fail as with no connection.
  bool offline = false;
  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    final path = o.uri.path;
    paths.add(path);
    if (offline && path.contains('/subs/')) throw DioException.connectionError(requestOptions: o, reason: 'offline');
    Object? data;
    if (path.endsWith('/catalog.json')) data = catalog;
    final m = RegExp(r'/subs/(\w+)\.\w+\.json$').firstMatch(path);
    if (m != null) data = subs[m.group(1)];
    if (data == null) return ResponseBody.fromString('not found', 404);
    return ResponseBody.fromString(
      jsonEncode(data),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Future<StaticRepository> repo([Map<String, Object> prefs = const {}, HttpClientAdapter? snapshot]) async {
  final local = await memoryStore({'level': 5.0, ...prefs});
  return StaticRepository(local, dio: Dio()..httpClientAdapter = snapshot ?? _Snapshot(), base: 'http://snapshot', now: () => DateTime.utc(2026, 12, 18, 12));
}

void main() {
  group('static search', () {
    test('title matches rank above description matches; prefixes and accents match', () async {
      final r = await repo();
      final res = await r.search('hano');
      expect([for (final v in res.videos) v.id], ['city0000001', 'city0000002']);
      expect((await r.search('cafe')).videos.single.id, 'city0000004');
    });

    test('subtitles widen recall, and such results are marked as said in the video', () async {
      final r = await repo();
      final res = await r.search('shinkansen');
      expect(res.videos.single.id, 'city0000003');
      expect(res.spokenMatches, {'city0000003'});
      expect((await r.search('hanoi')).spokenMatches, isEmpty, reason: 'title and description matches are not marked');
    });

    test('offline: one failed subtitle request, not one per video, and a later search tries again (review #40)', () async {
      final snap = _Snapshot()..offline = true;
      final r = await repo(const {}, snap);
      expect((await r.search('hanoi')).videos, hasLength(2), reason: 'titles still match');
      expect((await r.search('shinkansen')).videos, isEmpty);
      expect(snap.paths.where((p) => p.contains('/subs/')).length, lessThanOrEqualTo(8), reason: 'stops after the first batch of four, per search');
      snap.offline = false;
      snap.paths.clear();
      expect((await r.search('shinkansen')).videos.single.id, 'city0000003', reason: 'back online, subtitles load');
      expect(snap.paths.where((p) => p.contains('/subs/')), hasLength(6));
      snap.paths.clear();
      await r.search('shinkansen');
      expect(snap.paths.where((p) => p.contains('/subs/')), isEmpty, reason: 'loaded once');
    });

    test('all words first, then any word', () async {
      final r = await repo();
      final every = await r.search('night markets');
      expect(every.matchedAnyWord, isFalse);
      expect(every.videos.single.id, 'city0000002');
      final any = await r.search('bread zebra');
      expect(any.matchedAnyWord, isTrue);
      expect(any.videos.single.id, 'food0000002');
      expect((await r.search('zebra')).isEmpty, isTrue);
    });

    test('channels: matched by name, with follow state', () async {
      final r = await repo({
        'follows': [foodId],
      });
      final res = await r.search('food', filter: SearchFilter.channels);
      expect(res.videos, isEmpty);
      final c = res.channels.single;
      expect(c.id, foodId);
      expect(c.following, isTrue);
      expect(c.videoCount, 2);
      expect(c.levelRange, isNotEmpty);
    });

    test('My level keeps videos near the learner and topics filter', () async {
      final r = await repo();
      expect((await r.search('cooking', filter: SearchFilter.myLevel)).videos, isEmpty, reason: 'level 8.5 is far from 5');
      expect((await r.search('cooking')).videos, hasLength(1));
      expect((await r.search('hanoi', filter: SearchFilter.myLevel)).videos, hasLength(2));
      final trains = await r.search('', topic: 4);
      expect(trains.videos.single.id, 'city0000003');
    });

    test('suggestions list channels then videos', () async {
      final r = await repo();
      final s = await r.suggest('city');
      expect(s.first.isChannel, isTrue);
      expect(s.first.id, cityId);
      expect(await r.suggest('  '), isEmpty);
    });
  });

  group('static channels', () {
    test('channel page sorts latest or easiest first', () async {
      final r = await repo();
      final latest = await r.channelVideos(cityId);
      expect(latest.items.first.id, 'city0000001');
      final easiest = await r.channelVideos(cityId, sort: ChannelSort.easiest);
      expect(easiest.items.first.id, 'city0000004');
      expect((await r.channel(cityId)).title, 'City Diaries');
    });

    test('follow changes are announced and mute is kept on the device', () async {
      final r = await repo();
      final events = <(String, bool)>[];
      r.followChanges.listen(events.add);
      await r.setFollow(cityId, true);
      await Future<void>.delayed(Duration.zero);
      expect(events, [(cityId, true)]);
      await r.setChannelMuted(cityId, true);
      final followed = await r.followedChannels();
      expect(followed.single.muted, isTrue);
    });
  });

  group('static inbox', () {
    test('derived from followed channels: newest first, at most 3 per channel', () async {
      final r = await repo({
        'follows': [cityId, foodId],
      });
      final page = await r.notifications();
      final ids = [for (final i in page.items) i.video!.id];
      expect(ids, ['city0000001', 'food0000001', 'city0000002', 'city0000003', 'food0000002']);
      expect(page.unreadCount, 5);
    });

    test('old videos are not news: one per channel, already read', () async {
      final r = await repo({
        'follows': [cityId, foodId],
      });
      // A month later the snapshot's videos are all old.
      final later = StaticRepository(
        await memoryStore({
          'level': 5.0,
          'follows': [cityId, foodId],
        }),
        dio: Dio()..httpClientAdapter = _Snapshot(),
        base: 'http://snapshot',
        now: () => DateTime.utc(2027, 3, 1),
      );
      final page = await later.notifications();
      expect([for (final i in page.items) i.video!.id], ['city0000001', 'food0000001']);
      expect(page.items.every((i) => i.read), isTrue);
      expect(page.unreadCount, 0);
      expect(await later.unreadNotifications(), 0);
      expect((await r.notifications()).unreadCount, 5);
    });

    test('nothing without follows; read state is remembered', () async {
      expect((await (await repo()).notifications()).items, isEmpty);
      final r = await repo({
        'follows': [foodId],
      });
      final first = (await r.notifications()).items.first;
      await r.markNotificationsRead(ids: [first.id]);
      expect(await r.unreadNotifications(), 1);
      await r.markNotificationsRead(all: true);
      expect(await r.unreadNotifications(), 0);
      expect((await r.notifications()).items.every((i) => i.read), isTrue);
    });
  });
}
