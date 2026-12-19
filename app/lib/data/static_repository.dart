import '../features/search/text_match.dart';
import '../models/clip.dart';
import '../models/community_models.dart';
import '../models/discover_models.dart';
import 'clip_ranking.dart';

import 'dart:convert';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint, kDebugMode;

import '../core/config.dart';
import '../core/entitlements.dart' show FreeLimits;
import '../models/explain_dictation.dart';
import '../models/fsrs.dart' show CardState;
import '../models/growth.dart' show clipIdMatches;
import '../models/learning.dart';
import '../models/level.dart' show bandGap;
import '../models/models.dart';
import '../models/premium.dart';
import '../models/profile_models.dart';
import 'channel_vocab.dart';
import 'local_store.dart';
import 'community_repository.dart';
import 'repository.dart';

part 'static_discover.dart';
part 'static_premium.dart';
part 'static_profile.dart';
part 'static_community.dart'; // wave 3

/// Loads the subtitles of [ids] four at a time for an on-device index (search,
/// channel words). A missing file is reported as null; any other failure (offline)
/// stops the walk at once and rethrows, so a learner without a connection costs one
/// failed request, not one per video, and nothing is remembered as missing (#40).
Future<void> _walkSubtitles(
  Future<dynamic> Function(String path) json,
  List<String> ids,
  String lang,
  void Function(String id, Map<dynamic, dynamic>? subs) onLoad,
) async {
  for (var i = 0; i < ids.length; i += 4) {
    Object? stop;
    await Future.wait([
      for (final id in ids.skip(i).take(4))
        json('subs/$id.$lang.json').then(
          (j) => onLoad(id, j as Map),
          onError: (Object e) {
            if (e is NotFoundException || (e is DioException && e.response?.statusCode == 404)) {
              onLoad(id, null);
            } else {
              stop ??= e;
            }
          },
        ),
    ]);
    if (stop != null) throw stop!;
  }
}

/// Reads a published snapshot (catalog, subtitles, dictionary) and keeps the
/// learner's own state on the device. Used for the web preview, which has no
/// backend; ranking mirrors the server formula in a simplified form.
class StaticRepository with _StaticDiscover, _StaticProfile, _StaticPremium, _StaticCommunity, FollowChangeEvents implements SoloRepository, CommunityRepository {
  StaticRepository(this._local, {Dio? dio, String? base, this.onWatched, DateTime Function()? now})
    : _dio = dio ?? Dio(),
      _base = base ?? AppConfig.staticBase,
      _now = now ?? DateTime.now;

  @override
  final LocalStore _local;

  /// Streak (wave 2): seconds of video watched.
  final void Function(double seconds)? onWatched;
  final Dio _dio;
  final String _base;

  @override
  final DateTime Function() _now;

  Future<List<_Video>>? _catalog;
  Future<Map<String, dynamic>>? _dict;
  Future<List<Clip>>? _clips;

  @override
  Future<dynamic> _json(String path) async {
    final r = await _dio.get<dynamic>('$_base/$path', options: Options(responseType: ResponseType.plain));
    if (r.statusCode == 404) throw const NotFoundException();
    return jsonDecode(r.data as String);
  }

  @override
  Future<List<_Video>> _videos() =>
      _catalog ??= _json('catalog.json').then((j) => [for (final v in (j as Map)['videos'] as List) _Video((v as Map).cast<String, dynamic>())]);

  /// The snapshot dictionary of [lang]: {entries: lemma -> entry, forms: form -> lemma}.
  @override
  Future<Map<String, dynamic>> _dictionary(String lang) =>
      _dict ??= _json('dict.$lang.json').then((j) => (j as Map).cast<String, dynamic>()).catchError((Object e) {
        _dict = null; // let a later call retry
        throw e;
      });

  @override
  Future<_Video> _find(String id) async => (await _videos()).firstWhere((v) => v.card.id == id, orElse: () => throw const NotFoundException());

  @override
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
        // Nearest level first (by CEFR band, a step up before a step down), then
        // the score: a small catalog must never lead with its hardest videos (#8).
        int gap(_Video v) {
          final d = bandGap(v.card.level, _local.level);
          return d >= 0 ? 2 * d : -2 * d + 1;
        }
        list = all.where((v) => !done.contains(v.card.id)).toList()
          ..sort((a, b) {
            final g = gap(a).compareTo(gap(b));
            return g != 0 ? g : _score(b, _local.level, _local.topics, follows).compareTo(_score(a, _local.level, _local.topics, follows));
          });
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
  Future<void> saveProgress(String id, double positionSec, int durationSec, {double watchedDelta = 0}) async {
    await _local.saveProgress(id, positionSec, durationSec);
    if (watchedDelta > 0) onWatched?.call(watchedDelta);
  }

  @override
  Future<void> setFollow(String channelId, bool follow) async {
    final f = _local.follows;
    follow ? f.add(channelId) : f.remove(channelId);
    await _local.setFollows(f);
    notifyFollowChanged(channelId, follow); // wave 2: search + notifications
  }

  @override
  Future<DictEntry> lookup(String word, String lang, {bool audioOnly = false}) async {
    final dict = await _dictionary(lang);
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
  Future<void> deleteAccount({String? appleAuthorizationCode}) => _local.clearAll();

  // Wave 2: saved words, flashcards and streak stay on the device (LocalStore) -------

  @override
  bool get syncsLearnerState => false;

  @override
  Future<WordsDelta> wordsSince(String cursor) async => WordsDelta(items: const [], cursor: cursor, hasMore: false, limit: null);

  @override
  Future<void> putWord(SavedWord w, String lang, {bool legacy = false}) async {}

  @override
  Future<void> deleteWord(String lemma) async {}

  @override
  Future<void> postReviews(List<Map<String, Object?>> reviews) async {}

  @override
  Future<StreakSnapshot> postActivity(int tzOffsetMinutes, Map<String, ActivityTotals> days) async => const StreakSnapshot(current: 0, best: 0, days: []);

  @override
  Future<void> updateSettings(Map<String, Object?> patch) async {}

  // Dictation + AI explain (wave 2) -------------------------------------------
  // No server: dictation is counted on the device by the dictation feature, and AI
  // explain reads pre-generated sentence answers (data/explain/<id>.<lang>.json) and
  // keeps its Free counter on the device. Follow-up questions need the full app.

  final _explainFiles = <String, Future<List<StaticExplainItem>>>{};

  @override
  Future<List<VideoCard>> dictationSources() async {
    final recent = _local.progress.entries.where((e) => e.value[0] > 20).toList()..sort((a, b) => b.value[2].compareTo(a.value[2]));
    final out = <VideoCard>[];
    for (final e in recent.take(8)) {
      try {
        out.add(_withProgress((await _find(e.key)).card));
      } on NotFoundException {
        continue;
      }
    }
    return out;
  }

  @override
  Future<DictationDay> dictationToday(String day) async => DictationDay(day: day, used: 0, limit: FreeLimits.dictationPerDay, premium: false);

  @override
  Future<DictationDay> dictationDone(String day, String key, int correct, int total) async => dictationToday(day);

  @override
  Future<ExplainQuota> explainQuota() async =>
      ExplainQuota(premium: _devPremium, freeLimit: FreeLimits.aiExplainLifetime, freeUsed: _local.explainUsed.length.clamp(0, FreeLimits.aiExplainLifetime));

  Future<List<StaticExplainItem>> _explainItems(String videoId, String lang) => _explainFiles.putIfAbsent('$videoId.$lang', () async {
    try {
      final j = await _json('explain/$videoId.$lang.json') as Map;
      return [for (final it in (j['items'] as List? ?? const [])) StaticExplainItem.fromJson((it as Map).cast<String, dynamic>())];
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) return const <StaticExplainItem>[];
      _explainFiles.remove('$videoId.$lang'); // network trouble: try again next time
      rethrow;
    } on NotFoundException {
      return const <StaticExplainItem>[];
    } catch (e) {
      // No answers for this video: the hosting answered with the app page (not
      // JSON), or the file isn't one this version can read. Either way the learner
      // gets "works in the full app" and no Free use is spent.
      debugPrint('static explain: no answers for $videoId.$lang ($e)');
      return const <StaticExplainItem>[];
    }
  });

  @override
  Future<ExplainResult> explain({
    required String videoId,
    int? cue,
    double? at,
    String focus = '',
    required String lang,
    required String idempotencyKey,
  }) async {
    final List<StaticExplainItem> items;
    try {
      items = await _explainItems(videoId, lang);
    } catch (_) {
      throw const ExplainException(ExplainFailure.network);
    }
    StaticExplainItem? hit;
    for (final it in items) {
      if (cue != null ? it.cue == cue : (it.start - (at ?? -100)).abs() < 0.6) {
        hit = it;
        break;
      }
    }
    final used = [..._local.explainUsed];
    if (hit == null) {
      // A sentence without a preview answer can't have been explained before: with
      // no Free uses left that is the limit (and its Premium offer), not "works in
      // the full app", which the full app wouldn't do either (QA round 4 #18).
      if (!_devPremium && used.length >= FreeLimits.aiExplainLifetime) throw const ExplainException(ExplainFailure.limit);
      throw const ExplainException(ExplainFailure.fullAppOnly);
    }
    // One Free use = one sentence (video, line, language), whatever word was tapped,
    // as on the server. (Vietnamese keeps the key used before languages were added.)
    final key = lang == 'vi' ? '$videoId:${hit.cue}' : '$videoId:${hit.cue}:$lang';
    if (!_devPremium && !used.contains(key)) {
      if (used.length >= FreeLimits.aiExplainLifetime) throw const ExplainException(ExplainFailure.limit);
      used.add(key);
      await _local.setExplainUsed(used);
    }
    String translation = '';
    try {
      final cues = await subtitles(videoId, lang);
      translation = cues
          .firstWhere(
            (c) => c.index == hit!.cue,
            orElse: () => const Cue(index: 0, start: 0, end: 0, en: '', tr: ''),
          )
          .tr;
    } catch (_) {}
    return ExplainResult(
      id: 'static:$key',
      videoId: videoId,
      cue: hit.cue,
      sentence: hit.en,
      translation: translation,
      answer: hit.answer,
      followups: const [],
      followupsLeft: 0,
      quota: ExplainQuota(premium: _devPremium, freeLimit: FreeLimits.aiExplainLifetime, freeUsed: used.length.clamp(0, FreeLimits.aiExplainLifetime)),
      followupsSupported: false,
    );
  }

  @override
  Future<ExplainResult> explainFollowup(String id, String question, String idempotencyKey, {String focus = ''}) async =>
      throw const ExplainException(ExplainFailure.fullAppOnly);

  // Clips (wave 2) -----------------------------------------------------------
  // data/clips.json is written by `stctl export-static`; ranking runs on the device
  // (clip_ranking.dart mirrors the server), saves stay on the device.
  @override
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

  @override
  Future<Clip> clip(String id) async {
    // A full id, or the short one printed in the preview's share links.
    final found = (await _allClips()).where((c) => clipIdMatches(c.id, id)).take(2).toList();
    final c = found.length == 1 ? found.single : found.where((c) => c.id == id).firstOrNull;
    if (c == null) throw const NotFoundException();
    return _withLocalState(c, _local.follows, {for (final s in _local.savedClips) s.id});
  }
}

/// Same normalisation as the server: lower case, strip punctuation and a trailing 's.
String normalizeWord(String s) {
  var w = s.trim().toLowerCase().replaceAll('’', "'");
  w = w.replaceAll(RegExp(r"^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$", unicode: true), '');
  if (w.endsWith("'s")) w = w.substring(0, w.length - 2);
  return w;
}

/// A snapshot's topic weights without retired topics (a snapshot exported before
/// "TV Shows" was retired may still carry 7), so ranking and topic search ignore them.
Map<int, double> _activeTopicWeights(Object? raw) => {
  for (final e in ((raw as Map?) ?? const {}).entries)
    if (int.tryParse('${e.key}') case final id? when Topic.isActive(id)) id: (e.value as num).toDouble(),
};

class _Video {
  _Video(Map<String, dynamic> j)
    : card = VideoCard.fromJson(j),
      description = j['description'] as String? ?? '',
      channelDescription = j['channel_description'] as String? ?? '',
      channelSubscribers = (j['channel_subscribers'] as num?)?.toInt() ?? 0,
      popularity = (j['popularity'] as num?)?.toDouble() ?? 0,
      topics = _activeTopicWeights(j['topic_weights']);

  final VideoCard card;
  final String description;
  final String channelDescription; // Channel page (wave 2): exported with each video
  final int channelSubscribers;
  final double popularity;
  final Map<int, double> topics;
}
