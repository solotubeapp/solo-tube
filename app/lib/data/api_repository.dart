import 'package:dio/dio.dart';

import '../auth/auth_service.dart';
import '../core/config.dart';
import '../models/clip.dart';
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

  // Clips (wave 2) -----------------------------------------------------------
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
}
