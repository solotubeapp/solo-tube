import 'package:dio/dio.dart';

import '../auth/auth_service.dart';
import '../core/config.dart';
import '../models/explain_dictation.dart';
import '../models/models.dart';
import 'repository.dart';

/// Talks to the Go API. Every call carries the current Firebase ID token.
class ApiRepository implements SoloRepository {
  ApiRepository(this._auth, {Dio? dio})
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
  final Dio _dio;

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
  Future<void> saveProgress(String id, double positionSec, int durationSec, {double watchedDelta = 0}) => _dio.put(
    '/v1/videos/$id/progress',
    data: {
      'position_sec': positionSec,
      'duration_sec': durationSec,
      'watched_delta_sec': watchedDelta,
      'completed': durationSec > 0 && positionSec >= durationSec * 0.9,
    },
  );

  @override
  Future<void> setFollow(String channelId, bool follow) => follow ? _dio.put('/v1/channels/$channelId/follow') : _dio.delete('/v1/channels/$channelId/follow');

  @override
  Future<DictEntry> lookup(String word, String lang) async => DictEntry.fromJson(await _get('/v1/dictionary/${Uri.encodeComponent(word)}', {'lang': lang}));

  @override
  Future<void> sendEvents(String batchId, List<Map<String, Object?>> events) => _dio.post('/v1/events', data: {'batch_id': batchId, 'events': events});

  @override
  Future<void> mergeGuest(String guestToken) => _dio.post('/v1/me/merge', data: {'guest_token': guestToken});

  @override
  Future<void> deleteAccount() => _dio.delete('/v1/me');

  // Dictation + AI explain (wave 2) -------------------------------------------

  @override
  Future<List<VideoCard>> dictationSources() async {
    final j = await _get('/v1/dictation/sources');
    return [for (final v in (j['items'] as List? ?? const [])) VideoCard.fromJson((v as Map).cast<String, dynamic>())];
  }

  @override
  Future<DictationDay> dictationToday(String day) async => DictationDay.fromJson(await _get('/v1/dictation/today', {'day': day}));

  @override
  Future<DictationDay> dictationDone(String day, String key, int correct, int total) async {
    try {
      final r = await _dio.post<Map<String, dynamic>>('/v1/dictation/done', data: {'day': day, 'key': key, 'correct': correct, 'total': total});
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
  Future<ExplainResult> explainFollowup(String id, String question, String idempotencyKey) =>
      _explainCall('/v1/explain/$id/followup', {'question': question, 'idempotency_key': idempotencyKey});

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
