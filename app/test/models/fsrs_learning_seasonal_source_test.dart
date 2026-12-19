import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/features/seasonal/seasonal_controller.dart';
import 'package:solo_tube/models/fsrs.dart';
import 'package:solo_tube/models/learning.dart';

/// Answers every request with [status], [body] and [headers]; records what was asked.
class _Server implements HttpClientAdapter {
  _Server(this.status, this.body, {this.headers = const {}});
  final int status;
  final String body;
  final Map<String, List<String>> headers;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? b, Future<void>? cancel) async {
    requests.add(o);
    return ResponseBody.fromString(body, status, headers: {
      Headers.contentTypeHeader: ['application/json'],
      ...headers,
    });
  }

  @override
  void close({bool force = false}) {}
}

final _now = DateTime.utc(2026, 12, 19, 8);

Map<String, Object?> _pack(String id) => {'id': id, 'starts_at': '2026-12-01T00:00:00Z', 'ends_at': '2027-01-01T00:00:00Z'};

void main() {
  group('FSRS learning steps', () {
    test('hard on the first of one step waits 1.5 steps', () {
      final c = FsrsScheduler(enableFuzzing: false).review(FsrsCard.fresh(_now), Rating.hard, _now);
      expect(c.state, CardState.learning);
      expect(c.due.difference(_now), const Duration(minutes: 15));
    });

    test('with two steps, hard waits halfway on the first and repeats the second', () {
      final f = FsrsScheduler(enableFuzzing: false, learningSteps: const [Duration(minutes: 1), Duration(minutes: 11)]);
      final a = f.review(FsrsCard.fresh(_now), Rating.hard, _now);
      expect((a.step, a.due.difference(_now)), (0, const Duration(minutes: 6)));
      final b = f.review(a, Rating.good, a.due);
      expect((b.step, b.due.difference(a.due)), (1, const Duration(minutes: 11)));
      final c = f.review(b, Rating.hard, b.due);
      expect((c.step, c.due.difference(b.due)), (1, const Duration(minutes: 11)));
      final d = f.review(c, Rating.good, c.due);
      expect(d.state, CardState.review);
    });

    test('no learning steps: the first answer graduates', () {
      final c = FsrsScheduler(enableFuzzing: false, learningSteps: const []).review(FsrsCard.fresh(_now), Rating.again, _now);
      expect(c.state, CardState.review);
      expect(c.step, isNull);
      expect(c.due.difference(_now).inDays, greaterThanOrEqualTo(1));
    });

    test('the app scheduler is shared and fuzzes long intervals inside the range', () {
      expect(identical(FsrsScheduler.app, FsrsScheduler.app), isTrue);
      var card = FsrsScheduler.app.review(FsrsCard.fresh(_now), Rating.easy, _now, fuzz: 0);
      var at = _now;
      for (var i = 0; i < 4; i++) {
        at = card.due;
        card = FsrsScheduler.app.review(card, Rating.easy, at, fuzz: 0.999);
      }
      final lo = FsrsScheduler.app.review(card, Rating.good, card.due, fuzz: 0);
      final hi = FsrsScheduler.app.review(card, Rating.good, card.due, fuzz: 0.999);
      expect(hi.due.isAfter(lo.due), isTrue, reason: 'a long interval has a fuzz range');
    });
  });

  group('FsrsCard values', () {
    test('Rating.of falls back to good for an unknown value', () {
      expect(Rating.of(1), Rating.again);
      expect(Rating.of(9), Rating.good);
    });

    test('copyWith changes only what is given; step can be cleared', () {
      final c = FsrsCard(step: 1, stability: 2, difficulty: 5, due: _now, lastReview: _now, reps: 3, lapses: 1);
      expect(c.copyWith(), c);
      expect(c.copyWith().hashCode, c.hashCode);
      final d = c.copyWith(state: CardState.review, step: () => null, stability: 4, difficulty: 6, due: _now.add(const Duration(days: 1)), reps: 4, lapses: 2);
      expect((d.state, d.step, d.stability, d.difficulty, d.reps, d.lapses, d.lastReview), (CardState.review, null, 4.0, 6.0, 4, 2, _now));
      expect(d == c, isFalse);
      expect(c.copyWith(lastReview: _now.add(const Duration(hours: 1))).lastReview, _now.add(const Duration(hours: 1)));
    });
  });

  group('RemoteWord', () {
    test('reads a full server row', () {
      final w = RemoteWord.fromJson({
        'lemma': 'run',
        'deleted': false,
        'rev': 7,
        'word': 'running',
        'entry': {'lemma': 'run', 'meaning': 'chạy'},
        'sentence': 'I am running',
        'video_id': 'v1',
        'at': 12.5,
        'saved_at': '2026-12-01T10:00:00+07:00',
        'card': {'state': 2, 'stability': 3.0, 'difficulty': 5.0, 'due': '2026-12-03T00:00:00Z', 'reps': 1},
      });
      expect((w.lemma, w.deleted, w.rev), ('run', false, 7));
      expect((w.word.word, w.word.entry.lemma, w.word.sentence, w.word.videoId, w.word.at), ('running', 'run', 'I am running', 'v1', 12.5));
      expect(w.word.savedAt, DateTime.utc(2026, 12, 1, 3));
      expect(w.word.card!.state, CardState.review);
    });

    test('a tombstone with little else gets safe defaults; the lemma fills the entry', () {
      final before = DateTime.now().toUtc();
      final w = RemoteWord.fromJson({'lemma': 'go', 'deleted': true, 'card': 'bad'});
      expect((w.deleted, w.rev, w.word.word, w.word.entry.lemma, w.word.sentence, w.word.at, w.word.card), (true, 0, 'go', 'go', '', 0.0, null));
      expect(w.word.savedAt.isBefore(before), isFalse);
      expect(RemoteWord.fromJson(const {}).lemma, '');
    });

    test('WordLimitException reads as the reason', () {
      expect('${const WordLimitException()}', 'saved word limit reached');
    });
  });

  group('seasonal sources', () {
    test('API: a new pack with its ETag and refresh, sent without credentials', () async {
      final server = _Server(200, jsonEncode({'pack': _pack('tet'), 'refresh_sec': 60}), headers: {
        'etag': ['"v2"'],
      });
      final src = ApiSeasonalSource(dio: Dio()..httpClientAdapter = server);
      final r = await src.fetch(etag: '"v1"');
      expect(r.packs.single.id, 'tet');
      expect(r.etag, '"v2"');
      expect(r.refresh, const Duration(minutes: 10), reason: 'clamped to at least 10 minutes');
      expect(server.requests.single.path, '/v1/config/theme');
      expect(server.requests.single.headers['If-None-Match'], '"v1"');
      expect(server.requests.single.headers.containsKey('Authorization'), isFalse);
    });

    test('API: 304 keeps the cache; no ETag header when none is known; an unknown pack is dropped', () async {
      final notModified = await ApiSeasonalSource(dio: Dio()..httpClientAdapter = _Server(304, '')).fetch(etag: '"v1"');
      expect((notModified.notModified, notModified.etag, notModified.refresh), (true, '"v1"', const Duration(hours: 6)));

      final server = _Server(200, jsonEncode({'pack': _pack('nope'), 'refresh_sec': 999999}));
      final r = await ApiSeasonalSource(dio: Dio()..httpClientAdapter = server).fetch();
      expect(r.packs, isEmpty);
      expect(r.refresh, const Duration(hours: 24), reason: 'clamped to a day');
      expect(server.requests.single.headers.containsKey('If-None-Match'), isFalse);
    });

    test('API: another status is an error', () async {
      await expectLater(ApiSeasonalSource(dio: Dio()..httpClientAdapter = _Server(500, '{}')).fetch(), throwsA(isA<DioException>()));
    });

    test('static: theme.json lists the schedule; effects off applies to every pack', () async {
      final server = _Server(200, jsonEncode({'effects': false, 'packs': [_pack('tet'), _pack('nope'), 'junk']}));
      final r = await StaticSeasonalSource(dio: Dio()..httpClientAdapter = server, base: 'https://site/data').fetch();
      expect(r.packs.map((p) => p.id), ['tet']);
      expect(r.packs.single.effectsAllowed, isFalse);
      expect(server.requests.single.uri.toString(), 'https://site/data/theme.json');
    });

    test('static: switched off, or not an object, shows no theme', () async {
      for (final body in [jsonEncode({'enabled': false, 'packs': [_pack('tet')]}), '[]']) {
        final r = await StaticSeasonalSource(dio: Dio()..httpClientAdapter = _Server(200, body), base: 'b').fetch();
        expect(r.packs, isEmpty);
      }
      final r = await StaticSeasonalSource(dio: Dio()..httpClientAdapter = _Server(200, jsonEncode({'packs': [_pack('tet')]})), base: 'b').fetch();
      expect(r.packs.single.effectsAllowed, isTrue);
    });
  });
}
