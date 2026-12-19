import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/data/basic_words.dart';
import 'package:solo_tube/data/channel_vocab.dart';
import 'package:solo_tube/data/static_repository.dart';

import '../discover/fakes.dart' show memoryStore;

const cityId = 'UCcitycitycitycitycityci';
const foodId = 'UCfoodfoodfoodfoodfoodfo';

Map<String, Object?> _video(String id, String channelId, String channelTitle, String published, {String about = ''}) => {
  'id': id,
  'title': 'Video $id',
  'thumbnail_url': '',
  'duration_sec': 420,
  'published_at': published,
  'level': 5,
  'topic_ids': [4],
  'topic_weights': {'4': 1.0},
  'popularity': 0.5,
  'description': '',
  'channel': {'id': channelId, 'title': channelTitle, 'thumbnail_url': ''},
  'channel_description': about,
  'channel_subscribers': 1200,
};

final _catalog = {
  'videos': [
    _video('city0000001', cityId, 'City Diaries', '2026-12-10T10:00:00Z', about: 'Budget travel in big cities.'),
    _video('city0000002', cityId, 'City Diaries', '2026-12-08T10:00:00Z'),
    _video('city0000003', cityId, 'City Diaries', '2026-12-05T10:00:00Z'),
    _video('food0000001', foodId, 'Food Lab', '2026-12-09T10:00:00Z'),
  ],
};

Map<String, Object?> _subs(List<String> lines) => {
  'cues': [
    for (final l in lines) {'i': 1, 's': 0, 'e': 2, 'en': l, 'tr': ''},
  ],
};

final _allSubs = {
  // Same sentences as the API test (backend/internal/httpapi/profile_test.go).
  'city0000001': _subs(['Budgets matter. The budget for commuting is tight, the fare is high, and the weather is cold in London.']),
  'city0000002': _subs(['My budget for rent is small. People in London say commuting costs too much. What a fare. Weather!']),
  'city0000003': _subs(['A budget trip from London: we’re commuting by bus, fare paid. Volcano volcano volcano volcano. Weather.']),
  'food0000001': _subs(['Weather and budget talk in the kitchen.']),
};

final _dict = {
  'entries': {
    'budget': {'lemma': 'budget', 'meaning': 'ngân sách; dự toán'},
    'commute': {'lemma': 'commute', 'meaning': 'đi lại'},
    'weather': {'lemma': 'weather', 'meaning': 'thời tiết'},
  },
  'forms': {'budget': 'budget', 'budgets': 'budget', 'commute': 'commute', 'commuting': 'commute', 'weather': 'weather'},
};

class _Snapshot implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    final path = o.uri.path;
    Object? data;
    if (path.endsWith('/catalog.json')) data = _catalog;
    if (path.endsWith('/dict.vi.json')) data = _dict;
    final m = RegExp(r'/subs/(\w+)\.\w+\.json$').firstMatch(path);
    if (m != null) data = _allSubs[m.group(1)];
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

Future<StaticRepository> _repo(double level) async {
  final local = await memoryStore({'level': level, 'native_lang': 'vi'});
  return StaticRepository(local, dio: Dio()..httpClientAdapter = _Snapshot(), base: 'http://snapshot');
}

void main() {
  test('the basic word lists are a copy of the API list', () {
    final src = File('../backend/internal/vocab/basic_en.txt').readAsLinesSync();
    final t1 = <String>{}, t2 = <String>{};
    Set<String>? cur;
    for (final raw in src) {
      final l = raw.trim();
      if (l.isEmpty || l.startsWith('#')) continue;
      if (l == '[tier1]') {
        cur = t1;
      } else if (l == '[tier2]') {
        cur = t2;
      } else {
        cur!.add(l);
      }
    }
    expect(basicTier1, t1);
    expect(basicTier2, t2.difference(t1));
  });

  test('lemma counts: forms, names, contractions and short words', () {
    final counts = lemmaCounts('Budgets and the BUDGET. London, London! We’re in Paris; paris is nice. I am ok.', {'budgets': 'budget', 'budget': 'budget'});
    expect(counts['budget'], 2);
    expect(counts['London'], 2, reason: 'always capitalised: a name');
    expect(counts['paris'], 2, reason: 'once in lower case: a word');
    expect(counts.containsKey("we're"), isFalse);
    expect(counts.containsKey('am'), isFalse);
    expect(counts['the'], 1);
  });

  test('a brand capitalised inside sentences is a name, not the common word (QA round 4 #7)', () {
    const forms = {'apple': 'apple', 'apples': 'apple', 'phone': 'phone'};
    final tech = lemmaCounts('The new phone from Apple is here.\nApple says the phone is fast.\nI like what Apple did.', forms);
    expect(tech['Apple'], 3, reason: 'capitalised mid-sentence: the company');
    expect(tech.containsKey('apple'), isFalse);
    expect(tech['phone'], 2);
    // A cooking channel: the fruit, even when a line starts with it.
    final food = lemmaCounts('Apples are sweet.\nCut the apple in half. Add two apples and one Apple.', forms);
    expect(food['apple'], 4, reason: 'mostly lower case: the fruit');
    // Words in capitals are emphasis, not names.
    expect(lemmaCounts('We set a budget. Our BUDGET is small.', {'budget': 'budget'})['budget'], 2);
    // Ranking leaves the name out.
    final ranked = rankVocab(
      [for (final e in tech.entries) VocabStat(e.key, videos: 2, hits: e.value, df: 1)],
      sampled: 2,
      catalog: 100,
    );
    expect(ranked.map((w) => w.lemma), isNot(contains('Apple')));
  });

  test('ranking matches the API', () {
    // backend/internal/vocab/vocab_test.go TestRank
    final got = rankVocab(
      const [
        VocabStat('budget', videos: 5, hits: 40, df: 6),
        VocabStat('rent', videos: 4, hits: 20, df: 30),
        VocabStat('weather', videos: 5, hits: 30, df: 400),
        VocabStat('people', videos: 5, hits: 99, df: 900),
        VocabStat('London', videos: 5, hits: 50, df: 10),
        VocabStat('volcano', videos: 1, hits: 60, df: 1),
        VocabStat('x-ray', videos: 3, hits: 9, df: 2),
        VocabStat('commute', videos: 3, hits: 10, df: 0),
      ],
      sampled: 5,
      catalog: 1000,
    );
    expect([for (final w in got) w.lemma], ['budget', 'rent', 'commute', 'weather']);
    expect(got[3].tier, 2);
    expect([for (final w in vocabForLevel(got, 5)) w.lemma], ['budget', 'rent', 'commute']);
    expect(vocabForLevel(got, 4.4), hasLength(4));
    expect(rankVocab(const [VocabStat('volcano', videos: 1, hits: 3, df: 1)], sampled: 1, catalog: 10), hasLength(1));
  });

  test('chips print initialisms the dictionary stores lower-case in capitals', () {
    expect(displayLemma('gdp'), 'GDP');
    expect(displayLemma('i'), 'I', reason: 'the pronoun (QA round 7 Android L7)');
    for (final w in ["i'm", "i'll", "i've", "i'd", 'i’m']) {
      expect(displayLemma(w), 'I${w.substring(1)}');
    }
    for (final w in ['it', 'in', 'ice', "i'x", 'id']) {
      expect(displayLemma(w), w, reason: 'only the pronoun gets the capital');
    }
    expect(displayLemma('nfl'), 'NFL');
    expect(displayLemma('budget'), 'budget');
    expect(displayLemma('by'), 'by', reason: 'y counts as a vowel');
    for (final w in ['hmm', 'shh', 'mr', 'km', 'nth']) {
      expect(displayLemma(w), w);
    }
    expect(displayLemma('AI'), 'AI');
    expect(displayLemma('Gini'), 'Gini');
  });

  test('short glosses match the API', () {
    expect(shortGloss('ngân sách; dự toán'), 'ngân sách');
    expect(shortGloss('tiền thuê (nhà)'), 'tiền thuê');
    expect(shortGloss('đi lại, đi làm'), 'đi lại');
    expect(shortGloss('  đáng giá '), 'đáng giá');
    expect(shortGloss('một nghĩa rất rất dài không có dấu phẩy nào'), 'một nghĩa rất rất dài không…');
    expect(chipGloss('ram', 'bộ nhớ RAM'), 'bộ nhớ RAM');
  });

  test('chip glosses: two senses when they fit, not only the first (QA round 5 M4)', () {
    expect(chipGloss('button', 'cúc áo; nút bấm'), 'cúc áo; nút bấm');
    expect(chipGloss('accent', 'giọng (vùng miền); trọng âm; điểm nhấn'), 'giọng; trọng âm', reason: 'notes in brackets go');
    expect(chipGloss('commute', 'đi lại, đi làm'), 'đi lại', reason: 'commas join shades of one sense');
    expect(chipGloss('bear', 'mang; chịu đựng; sinh (con); con gấu'), 'mang; chịu đựng');
    expect(chipGloss('x', 'một nghĩa khá dài ở đây; nghĩa thứ hai'), 'một nghĩa khá dài ở đây', reason: 'two would not fit');
    expect(chipGloss('x', 'một nghĩa rất rất dài không có dấu phẩy nào; hai'), 'một nghĩa rất rất dài không…');
    expect(chipGloss('x', 'đi; đi'), 'đi', reason: 'a repeated sense once');
    expect(chipGloss('chip', 'Chip; vi mạch'), 'vi mạch', reason: 'a sense that repeats the word says nothing');
    expect(chipGloss('chip', 'chip'), '');
    expect(chipGloss('x', ' ; '), '');
    expect(chipGloss('x', ''), '');
  });

  group('static preview', () {
    test('channel words: the API rules on the snapshot subtitles, by level', () async {
      final beginner = await _repo(3);
      // "budget" is also in the other channel's video, so the rarer "commute" ranks first;
      // words with a meaning come before "fare" (no dictionary entry); names, basic
      // words and one video's topic ("volcano") never show.
      expect(
        [for (final w in await beginner.channelWords(cityId)) '${w.lemma}=${w.meaning}'],
        ['commute=đi lại', 'budget=ngân sách; dự toán', 'weather=thời tiết', 'fare='],
      );
      final b1 = await _repo(6);
      expect([for (final w in await b1.channelWords(cityId)) w.lemma], ['commute', 'budget', 'fare'], reason: 'everyday words are left out from B1');
      expect([for (final w in await b1.channelWords(cityId, limit: 1)) w.lemma], ['commute']);
      // A one-video channel keeps words from that video ("kitchen" is everyday, "talk" basic).
      expect([for (final w in await b1.channelWords(foodId)) w.lemma], ['budget']);
    });

    test('channel page carries the exported description', () async {
      final r = await _repo(5);
      final c = await r.channel(cityId);
      expect(c.description, 'Budget travel in big cities.');
      expect(c.subscriberCount, 1200);
    });
  });
}
