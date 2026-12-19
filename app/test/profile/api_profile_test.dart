import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/data/api_repository.dart';
import 'package:solo_tube/data/repository.dart';

import '../support/dictation_fakes.dart' show FakeAuth;

/// Records requests and answers from a path -> JSON table (404 otherwise).
class _Server implements HttpClientAdapter {
  _Server(this.answers);
  final Map<String, Object?> answers;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    requests.add(o);
    final key = '${o.method} ${o.uri.path}';
    if (!answers.containsKey(key)) return ResponseBody.fromString('{"error":{"code":"not_found"}}', 404);
    final a = answers[key];
    if (a == null) return ResponseBody.fromString('', 204);
    return ResponseBody.fromString(
      jsonEncode(a),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Map<String, Object?> _video(String id, String at) => {
  'id': id,
  'title': 'Video $id',
  'thumbnail_url': '',
  'duration_sec': 300,
  'published_at': '2026-12-01T00:00:00Z',
  'level': 5,
  'topic_ids': [4],
  'channel': {'id': 'UCaaaaaaaaaaaaaaaaaaaaaa', 'title': 'City Diaries', 'thumbnail_url': ''},
  'position_sec': 30,
  'completed': false,
  'at': at,
};

void main() {
  test('profile and channel calls: paths, parameters and parsing', () async {
    final server = _Server({
      'PUT /v1/videos/aaaaaaaaaaa/save': null,
      'DELETE /v1/videos/aaaaaaaaaaa/save': null,
      'GET /v1/me/saved-videos': {
        'items': [_video('aaaaaaaaaaa', '2026-12-18T02:00:00Z')],
        'next_cursor': 'c1',
        'total': 21,
      },
      'GET /v1/me/history': {
        'items': [_video('bbbbbbbbbbb', '2026-12-17T02:00:00Z')],
      },
      'GET /v1/me/watch-time': {
        'days': [
          {'day': '2026-12-17', 'watch_sec': 0},
          {'day': '2026-12-18', 'watch_sec': 640},
        ],
      },
      'GET /v1/channels/UCaaaaaaaaaaaaaaaaaaaaaa/words': {
        'words': [
          {'lemma': 'budget', 'meaning': 'ngân sách'},
          {'lemma': 'fare', 'meaning': ''},
        ],
      },
      'GET /v1/channels/UCaaaaaaaaaaaaaaaaaaaaaa/clips': {'items': <Object>[], 'next_cursor': 'k2'},
      'PUT /v1/videos/aaaaaaaaaaa/progress': null,
    });
    final repo = ApiRepository(FakeAuth(), dio: Dio()..httpClientAdapter = server);

    await repo.saveVideo('aaaaaaaaaaa', true);
    await repo.saveVideo('aaaaaaaaaaa', false);
    await expectLater(repo.saveVideo('zzzzzzzzzzz', true), throwsA(isA<NotFoundException>()));

    final saved = await repo.savedVideos();
    expect(saved.total, 21);
    expect(saved.nextCursor, 'c1');
    expect(saved.items.single.video.id, 'aaaaaaaaaaa');
    expect(saved.items.single.video.positionSec, 30);
    expect(saved.items.single.at, DateTime.utc(2026, 12, 18, 2).toLocal());
    await repo.savedVideos(cursor: 'c1');
    expect(server.requests.last.queryParameters, {'cursor': 'c1'});

    final history = await repo.watchHistory();
    expect(history.items.single.video.id, 'bbbbbbbbbbb');
    expect(history.total, isNull);

    expect(await repo.watchTime(7, 420), {'2026-12-17': 0, '2026-12-18': 640});
    expect(server.requests.last.queryParameters, {'days': '7', 'tz_offset': '420'});

    final words = await repo.channelWords('UCaaaaaaaaaaaaaaaaaaaaaa', limit: 4);
    expect([for (final w in words) '${w.lemma}=${w.meaning}'], ['budget=ngân sách', 'fare=']);
    expect(server.requests.last.queryParameters, {'limit': '4'});

    final clips = await repo.channelClips('UCaaaaaaaaaaaaaaaaaaaaaa');
    expect(clips.nextCursor, 'k2');

    // Progress saves carry the device's UTC offset, so watched time lands on the local day.
    await repo.saveProgress('aaaaaaaaaaa', 30, 300, watchedDelta: 10);
    expect((server.requests.last.data as Map)['tz_offset'], DateTime.now().timeZoneOffset.inMinutes);
  });
}
