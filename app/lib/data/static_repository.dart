import 'dart:convert';

import 'package:dio/dio.dart';

import '../core/config.dart';
import '../models/clip.dart';
import '../models/models.dart';
import 'clip_ranking.dart';
import 'local_store.dart';
import 'repository.dart';

/// Reads a published snapshot (catalog, subtitles, dictionary) and keeps the
/// learner's own state on the device. Used for the web preview, which has no
/// backend; ranking mirrors the server formula in a simplified form.
class StaticRepository implements SoloRepository {
  StaticRepository(this._local, {Dio? dio, String? base}) : _dio = dio ?? Dio(), _base = base ?? AppConfig.staticBase;

  final LocalStore _local;
  final Dio _dio;
  final String _base;

  Future<List<_Video>>? _catalog;
  Future<Map<String, dynamic>>? _dict;
  Future<List<Clip>>? _clips;

  Future<dynamic> _json(String path) async {
    final r = await _dio.get<dynamic>('$_base/$path', options: Options(responseType: ResponseType.plain));
    if (r.statusCode == 404) throw const NotFoundException();
    return jsonDecode(r.data as String);
  }

  Future<List<_Video>> _videos() =>
      _catalog ??= _json('catalog.json').then((j) => [for (final v in (j as Map)['videos'] as List) _Video((v as Map).cast<String, dynamic>())]);

  Future<_Video> _find(String id) async => (await _videos()).firstWhere((v) => v.card.id == id, orElse: () => throw const NotFoundException());

  VideoCard _withProgress(VideoCard c) {
    final p = _local.progress[c.id];
    if (p == null) return c;
    return c.withProgress(p[0].toDouble(), c.durationSec > 0 && p[0] >= c.durationSec * 0.9);
  }

  @override
  Future<UserProfile> me() async => UserProfile(
    id: _local.guestId ?? 'guest',
    isAnonymous: true,
    nativeLang: _local.nativeLang,
    level: _local.level,
    topics: _local.topics,
    onboarded: _local.onboarded,
  );

  @override
  Future<UserProfile> updateProfile({String? nativeLang, double? level, List<int>? topics, bool onboarded = false}) async {
    if (nativeLang != null) await _local.setNativeLang(nativeLang);
    if (level != null) await _local.setLevel(level);
    if (topics != null) await _local.setTopics(topics);
    if (onboarded) await _local.setOnboarded(true);
    return me();
  }

  /// Simplified server score: topic match, level fit (target slightly above the
  /// learner), freshness and follows.
  double _score(_Video v, double level, List<int> topics, Set<String> follows) {
    final topic = v.topics.entries.where((e) => topics.contains(e.key)).fold<double>(0, (a, e) => a + e.value);
    final fit = (1 - ((v.card.level - (level + 0.3)).abs() / 1.5)).clamp(0.0, 1.0);
    final ageDays = DateTime.now().difference(v.card.publishedAt ?? DateTime(2020)).inHours / 24;
    final fresh = ageDays < 0 ? 1.0 : 1 / (1 + ageDays / 30);
    return 0.35 * topic + 0.3 * fit + 0.15 * fresh + 0.1 * (follows.contains(v.card.channel.id) ? 1 : 0) + 0.1 * v.popularity;
  }

  @override
  Future<FeedPage> feed(FeedTab tab, {String? cursor}) async {
    if (cursor != null) return const FeedPage([], null); // the snapshot fits on one page
    final all = await _videos();
    final follows = _local.follows;
    List<_Video> list;
    switch (tab) {
      case FeedTab.forYou:
        final done = {
          for (final e in _local.progress.entries)
            if (e.value[1] > 0 && e.value[0] >= e.value[1] * 0.9) e.key,
        };
        list = all.where((v) => !done.contains(v.card.id)).toList()
          ..sort((a, b) => _score(b, _local.level, _local.topics, follows).compareTo(_score(a, _local.level, _local.topics, follows)));
      case FeedTab.following:
        list = all.where((v) => follows.contains(v.card.channel.id)).toList()
          ..sort((a, b) => (b.card.publishedAt ?? DateTime(0)).compareTo(a.card.publishedAt ?? DateTime(0)));
      case FeedTab.trending:
        list = [...all]..sort((a, b) => b.popularity.compareTo(a.popularity));
    }
    return FeedPage([for (final v in list) _withProgress(v.card)], null);
  }

  @override
  Future<VideoCard?> continueWatching() async {
    final entries = _local.progress.entries.where((e) => e.value[0] > 10 && (e.value[1] == 0 || e.value[0] < e.value[1] * 0.9)).toList()
      ..sort((a, b) => b.value[2].compareTo(a.value[2]));
    for (final e in entries) {
      try {
        return _withProgress((await _find(e.key)).card);
      } on NotFoundException {
        continue;
      }
    }
    return null;
  }

  @override
  Future<VideoDetail> video(String id) async {
    final v = await _find(id);
    return VideoDetail(card: _withProgress(v.card), description: v.description, following: _local.follows.contains(v.card.channel.id));
  }

  @override
  Future<List<VideoCard>> related(String id) async {
    final me = await _find(id);
    final all = await _videos();
    final others = all.where((v) => v.card.id != id).toList()
      ..sort((a, b) {
        double s(_Video v) => v.topics.keys.where(me.topics.containsKey).length - (v.card.level - _local.level).abs() / 3;
        return s(b).compareTo(s(a));
      });
    return [for (final v in others.take(10)) _withProgress(v.card)];
  }

  @override
  Future<List<Cue>> subtitles(String id, String lang) async {
    final j = await _json('subs/$id.$lang.json') as Map;
    return [for (final c in j['cues'] as List) Cue.fromJson((c as Map).cast<String, dynamic>())];
  }

  @override
  Future<void> saveProgress(String id, double positionSec, int durationSec, {double watchedDelta = 0}) => _local.saveProgress(id, positionSec, durationSec);

  @override
  Future<void> setFollow(String channelId, bool follow) {
    final f = _local.follows;
    follow ? f.add(channelId) : f.remove(channelId);
    return _local.setFollows(f);
  }

  @override
  Future<DictEntry> lookup(String word, String lang) async {
    final dict = await (_dict ??= _json('dict.$lang.json').then((j) => (j as Map).cast<String, dynamic>()));
    final forms = (dict['forms'] as Map).cast<String, dynamic>();
    final entries = (dict['entries'] as Map).cast<String, dynamic>();
    final key = normalizeWord(word);
    final lemma = forms[key] as String? ?? key;
    final e = entries[lemma] ?? entries[key];
    if (e == null) throw const NotFoundException();
    return DictEntry.fromJson((e as Map).cast<String, dynamic>());
  }

  @override
  Future<void> sendEvents(String batchId, List<Map<String, Object?>> events) async {}

  @override
  Future<void> mergeGuest(String guestToken) async {}

  @override
  Future<void> deleteAccount() => _local.clearAll();

  // Clips (wave 2) -----------------------------------------------------------
  // data/clips.json is written by `stctl export-static`; ranking runs on the device
  // (clip_ranking.dart mirrors the server), saves stay on the device.
  Future<List<Clip>> _allClips() =>
      _clips ??= _json('clips.json')
          .then((j) => [for (final c in (j as Map)['clips'] as List) Clip.fromJson((c as Map).cast<String, dynamic>())])
          .catchError((Object e) {
            _clips = null; // let a later visit retry (offline, deploy in progress)
            throw e;
          });

  Clip _withLocalState(Clip c, Set<String> follows, Set<String> saved) => c.copyWith(following: follows.contains(c.channel.id), saved: saved.contains(c.id));

  @override
  Future<ClipPage> clipsFeed(ClipTab tab, {String? cursor}) async {
    if (cursor != null) return const ClipPage([], null); // the snapshot fits on one page
    final all = await _allClips();
    final follows = _local.follows;
    final saved = {for (final c in _local.savedClips) c.id};
    final list = switch (tab) {
      ClipTab.forYou => rankClips(all, level: _local.level, topics: _local.topics, follows: follows, seen: _local.seenClips.keys.toSet()),
      ClipTab.following => followingClips(all, follows),
    };
    return ClipPage([for (final c in list) _withLocalState(c, follows, saved)], null);
  }

  @override
  Future<void> saveClip(String clipId, bool saved) async {} // the device list is the store

  @override
  Future<ClipPage> savedClips({String? cursor}) async => ClipPage(cursor != null ? const [] : _local.savedClips, null);
}

/// Same normalisation as the server: lower case, strip punctuation and a trailing 's.
String normalizeWord(String s) {
  var w = s.trim().toLowerCase().replaceAll('’', "'");
  w = w.replaceAll(RegExp(r"^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$", unicode: true), '');
  if (w.endsWith("'s")) w = w.substring(0, w.length - 2);
  return w;
}

class _Video {
  _Video(Map<String, dynamic> j)
    : card = VideoCard.fromJson(j),
      description = j['description'] as String? ?? '',
      popularity = (j['popularity'] as num?)?.toDouble() ?? 0,
      topics = {for (final e in ((j['topic_weights'] as Map?) ?? const {}).entries) int.parse('${e.key}'): (e.value as num).toDouble()};

  final VideoCard card;
  final String description;
  final double popularity;
  final Map<int, double> topics;
}
