import 'package:dio/dio.dart';

import '../auth/auth_service.dart';
import '../core/config.dart';
import '../core/device_identity.dart';
import '../models/clip.dart';
import '../models/community_models.dart';
import '../models/discover_models.dart';
import '../models/explain_dictation.dart';
import '../models/learning.dart';
import '../models/models.dart';
import '../models/premium.dart';
import '../models/profile_models.dart';
import 'community_repository.dart';
import 'repository.dart';

part 'api_discover.dart';
part 'api_premium.dart';
part 'api_profile.dart';
part 'api_community.dart'; // wave 3

/// Talks to the Go API. Every call carries the current Firebase ID token.
class ApiRepository with _ApiDiscover, _ApiProfile, _ApiPremium, _ApiCommunity, FollowChangeEvents implements SoloRepository, CommunityRepository {
  ApiRepository(this._auth, {Dio? dio, this.onWatched, this.device})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              baseUrl: AppConfig.apiBase,
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 20),
              contentType: 'application/json',
            ),
          ) {
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (o, h) async {
          final t = await _auth.idToken();
          if (t != null) o.headers['Authorization'] = 'Bearer $t';
          // Wave 3: Premium is per device (at most 3), so every request names its device.
          final d = device;
          if (d != null) o.headers.addAll(d.headers);
          h.next(o);
        },
        onError: (e, h) async {
          // Token expired between fetch and use: refresh once and retry.
          if (e.response?.statusCode == 401 && e.requestOptions.extra['retried'] != true) {
            final t = await _auth.idToken(forceRefresh: true);
            if (t != null) {
              final o = e.requestOptions..extra['retried'] = true;
              o.headers['Authorization'] = 'Bearer $t';
              try {
                return h.resolve(await _dio.fetch(o));
              } on DioException catch (e2) {
                return h.next(e2);
              }
            }
          }
          h.next(e);
        },
      ),
    );
  }

  final AuthService _auth;
  @override
  final Dio _dio;

  /// The authenticated HTTP client, for the API clients of other features
  /// (growth_repository.dart) so every call carries the same headers.
  Dio get http => _dio;

  /// Streak (wave 2): seconds of video watched, reported once the server has them.
  final void Function(double seconds)? onWatched;

  /// This install (wave 3: Premium device limit); sent with every request.
  final DeviceIdentity? device;

  @override
  Future<Map<String, dynamic>> _get(String path, [Map<String, dynamic>? q]) async {
    try {
      final r = await _dio.get<Map<String, dynamic>>(path, queryParameters: q);
      return r.data ?? const {};
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) throw const NotFoundException();
      rethrow;
    }
  }

  @override
  Future<UserProfile> me() async => UserProfile.fromJson(await _get('/v1/me'));

  @override
  Future<UserProfile> updateProfile({String? nativeLang, double? level, List<int>? topics, bool onboarded = false}) async {
    final r = await _dio.patch<Map<String, dynamic>>(
      '/v1/me',
      data: {'native_lang': ?nativeLang, 'level': ?level, 'topics': ?topics, if (onboarded) 'onboarded': true},
    );
    return UserProfile.fromJson(r.data!);
  }

  @override
  Future<FeedPage> feed(FeedTab tab, {String? cursor}) async {
    final j = await _get('/v1/feed/${tab.path}', {'cursor': ?cursor});
    return FeedPage([for (final v in (j['items'] as List? ?? const [])) VideoCard.fromJson((v as Map).cast<String, dynamic>())], j['next_cursor'] as String?);
  }

  @override
  Future<VideoCard?> continueWatching() async {
    final j = await _get('/v1/continue');
    final item = j['item'];
    return item == null ? null : VideoCard.fromJson((item as Map).cast<String, dynamic>());
  }

  @override
  Future<VideoDetail> video(String id) async => VideoDetail.fromJson(await _get('/v1/videos/$id'));

  @override
  Future<List<VideoCard>> related(String id) async {
    final j = await _get('/v1/videos/$id/related');
    return [for (final v in (j['items'] as List? ?? const [])) VideoCard.fromJson((v as Map).cast<String, dynamic>())];
  }

  @override
  Future<List<Cue>> subtitles(String id, String lang) async {
    final j = await _get('/v1/videos/$id/subtitles', {'lang': lang});
    return [for (final c in (j['cues'] as List? ?? const [])) Cue.fromJson((c as Map).cast<String, dynamic>())];
  }

  @override
  Future<void> saveProgress(String id, double positionSec, int durationSec, {double watchedDelta = 0}) async {
    await _dio.put(
      '/v1/videos/$id/progress',
      data: {
        'position_sec': positionSec,
        'duration_sec': durationSec,
        'watched_delta_sec': watchedDelta,
        'completed': durationSec > 0 && positionSec >= durationSec * 0.9,
        'tz_offset': DateTime.now().timeZoneOffset.inMinutes, // Profile: minutes watched per local day
      },
    );
    // The player resends an unsaved delta with its next save, so count it only now.
    if (watchedDelta > 0) onWatched?.call(watchedDelta);
  }

  @override
  Future<void> setFollow(String channelId, bool follow) async {
    await (follow ? _dio.put<void>('/v1/channels/$channelId/follow') : _dio.delete<void>('/v1/channels/$channelId/follow'));
    notifyFollowChanged(channelId, follow); // wave 2: search + notifications
  }

  @override
  Future<DictEntry> lookup(String word, String lang, {bool audioOnly = false}) async => DictEntry.fromJson(
    await _get('/v1/dictionary/${Uri.encodeComponent(word)}', {
      'lang': lang,
      'src': audioOnly ? 'audio' : 'ref',
      'tz_offset': '${DateTime.now().timeZoneOffset.inMinutes}',
    }),
  );

  @override
  Future<void> sendEvents(String batchId, List<Map<String, Object?>> events) => _dio.post('/v1/events', data: {'batch_id': batchId, 'events': events});

  @override
  Future<void> mergeGuest(String guestToken) => _dio.post('/v1/me/merge', data: {'guest_token': guestToken});

  @override
  Future<void> deleteAccount({String? appleAuthorizationCode}) async {
    try {
      await _dio.delete<void>('/v1/me', data: appleAuthorizationCode == null ? null : {'apple_authorization_code': appleAuthorizationCode});
    } on DioException catch (e) {
      final f = accountDeletionFailureOf(e);
      if (f != null) throw AccountDeletionException(f);
      rethrow;
    }
  }

  // Wave 2: saved words, flashcards, streak ---------------------------------------

  @override
  bool get syncsLearnerState => true;

  @override
  Future<WordsDelta> wordsSince(String cursor) async => WordsDelta.fromJson(await _get('/v1/words', {'since': cursor}));

  @override
  Future<void> putWord(SavedWord w, String lang, {bool legacy = false}) async {
    try {
      await _dio.put(
        '/v1/words/${Uri.encodeComponent(w.key)}',
        data: {
          'word': w.word.length > 64 ? w.word.substring(0, 64) : w.word,
          'lang': lang,
          'entry': w.entry.toJson(),
          'sentence': w.sentence.length > 1000 ? w.sentence.substring(0, 1000) : w.sentence,
          'video_id': w.videoId,
          'at': w.at,
          'saved_at': w.savedAt.toUtc().toIso8601String(),
          if (legacy) 'legacy': true,
        },
      );
    } on DioException catch (e) {
      final body = e.response?.data;
      if (e.response?.statusCode == 403 && body is Map && (body['error'] as Map?)?['code'] == 'word_limit') throw const WordLimitException();
      rethrow;
    }
  }

  @override
  Future<void> deleteWord(String lemma) => _dio.delete('/v1/words/${Uri.encodeComponent(lemma)}');

  @override
  Future<void> postReviews(List<Map<String, Object?>> reviews) => _dio.post('/v1/words/reviews', data: {'reviews': reviews});

  @override
  Future<StreakSnapshot> postActivity(int tzOffsetMinutes, Map<String, ActivityTotals> days) async {
    final r = await _dio.post<Map<String, dynamic>>(
      '/v1/streak/activity',
      data: {
        'tz_offset': tzOffsetMinutes,
        'days': [
          for (final e in days.entries) {'day': e.key, 'watch_sec': e.value.watchSec, 'reviews': e.value.reviews, 'dictation': e.value.dictation},
        ],
      },
    );
    return StreakSnapshot.fromJson(r.data ?? const {});
  }

  @override
  Future<void> updateSettings(Map<String, Object?> patch) => _dio.patch('/v1/me/settings', data: patch);

  // Dictation + AI explain (wave 2) -------------------------------------------

  @override
  Future<List<VideoCard>> dictationSources() async {
    final j = await _get('/v1/dictation/sources');
    return [for (final v in (j['items'] as List? ?? const [])) VideoCard.fromJson((v as Map).cast<String, dynamic>())];
  }

  /// The server counts dictation days in the learner's time zone (it keeps the offset
  /// and decides which day is today; `day` only matters for a completion sent late).
  static int _tzOffset() => DateTime.now().timeZoneOffset.inMinutes;

  @override
  Future<DictationDay> dictationToday(String day) async =>
      DictationDay.fromJson(await _get('/v1/dictation/today', {'day': day, 'tz_offset': '${_tzOffset()}'}));

  @override
  Future<DictationDay> dictationDone(String day, String key, int correct, int total) async {
    try {
      final r = await _dio.post<Map<String, dynamic>>(
        '/v1/dictation/done',
        data: {'day': day, 'tz_offset': _tzOffset(), 'key': key, 'correct': correct, 'total': total},
      );
      return DictationDay.fromJson(r.data ?? const {});
    } on DioException catch (e) {
      final body = e.response?.data;
      if (e.response?.statusCode == 403 && body is Map && body['today'] is Map) {
        throw DictationLimitException(DictationDay.fromJson((body['today'] as Map).cast<String, dynamic>()));
      }
      rethrow;
    }
  }

  @override
  Future<ExplainQuota> explainQuota() async => ExplainQuota.fromJson(await _get('/v1/explain/quota'));

  @override
  Future<ExplainResult> explain({required String videoId, int? cue, double? at, String focus = '', required String lang, required String idempotencyKey}) =>
      _explainCall('/v1/explain', {
        'video_id': videoId,
        'cue': ?cue,
        if (cue == null) 'at': ?at,
        if (focus.isNotEmpty) 'focus': focus,
        'lang': lang,
        'idempotency_key': idempotencyKey,
      });

  @override
  Future<ExplainResult> explainFollowup(String id, String question, String idempotencyKey, {String focus = ''}) =>
      _explainCall('/v1/explain/$id/followup', {'question': question, 'idempotency_key': idempotencyKey, if (focus.isNotEmpty) 'focus': focus});

  /// The model can take a while: AI explain calls get a longer receive timeout.
  Future<ExplainResult> _explainCall(String path, Map<String, Object?> body) async {
    try {
      final r = await _dio.post<Map<String, dynamic>>(
        path,
        data: body,
        options: Options(receiveTimeout: const Duration(seconds: 45)),
      );
      return ExplainResult.fromJson(r.data ?? const {});
    } on DioException catch (e) {
      throw ExplainException(explainFailureOf(e));
    }
  }

  // Clips (wave 2) -----------------------------------------------------------
  @override
  ClipPage _clipPage(Map<String, dynamic> j) => ClipPage(
    [for (final c in (j['items'] as List? ?? const [])) Clip.fromJson((c as Map).cast<String, dynamic>())],
    j['next_cursor'] as String?,
    requestId: j['request_id'] as String?,
  );

  @override
  Future<ClipPage> clipsFeed(ClipTab tab, {String? cursor}) async => _clipPage(await _get('/v1/clips/feed/${tab.path}', {'cursor': ?cursor}));

  @override
  Future<void> saveClip(String clipId, bool saved) async {
    try {
      await (saved ? _dio.put('/v1/clips/$clipId/save') : _dio.delete('/v1/clips/$clipId/save'));
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) throw const NotFoundException();
      rethrow;
    }
  }

  @override
  Future<ClipPage> savedClips({String? cursor}) async => _clipPage(await _get('/v1/clips/saved', {'cursor': ?cursor}));

  @override
  Future<Clip> clip(String id) async => Clip.fromJson(await _get('/v1/clips/${Uri.encodeComponent(id)}'));
}

/// Maps a DELETE /v1/me error the server names to what the app does next; null for
/// anything else (network errors, unexpected answers).
AccountDeletionFailure? accountDeletionFailureOf(DioException e) {
  final body = e.response?.data;
  final code = body is Map && body['error'] is Map ? (body['error'] as Map)['code'] : null;
  return switch ((e.response?.statusCode, code)) {
    (409, 'apple_reauth_required') => AccountDeletionFailure.appleReauthRequired,
    (400, 'apple_code_invalid') => AccountDeletionFailure.appleCodeInvalid,
    (502, 'apple_revoke_failed') => AccountDeletionFailure.appleRevokeFailed,
    (500, 'delete_failed') => AccountDeletionFailure.deleteFailed,
    (502, 'auth_delete_failed') => AccountDeletionFailure.signInDeleteFailed,
    _ => null,
  };
}

/// Maps an AI explain HTTP error to what the app shows.
ExplainFailure explainFailureOf(DioException e) {
  final r = e.response;
  if (r == null) return ExplainFailure.network;
  final body = r.data;
  final code = body is Map && body['error'] is Map ? '${(body['error'] as Map)['code']}' : '';
  return switch (code) {
    'sign_in_required' => ExplainFailure.signInRequired,
    'explain_limit' => ExplainFailure.limit,
    'followup_limit' => ExplainFailure.followupLimit,
    'explain_daily_cap' => ExplainFailure.dailyCap,
    'not_found' => ExplainFailure.notFound,
    _ => r.statusCode == 404 ? ExplainFailure.notFound : ExplainFailure.unavailable,
  };
}
