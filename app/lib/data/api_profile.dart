part of 'api_repository.dart';

/// Profile and Channel pages against the Go API (wave 2, QA #10).
mixin _ApiProfile {
  Dio get _dio;
  Future<Map<String, dynamic>> _get(String path, [Map<String, dynamic>? q]);
  ClipPage _clipPage(Map<String, dynamic> j);

  VideoListPage _listed(Map<String, dynamic> j) => VideoListPage(
    [for (final v in (j['items'] as List? ?? const [])) ListedVideo.fromJson((v as Map).cast<String, dynamic>())],
    j['next_cursor'] as String?,
    total: (j['total'] as num?)?.toInt(),
  );

  Future<void> saveVideo(String videoId, bool saved) async {
    try {
      await (saved ? _dio.put('/v1/videos/$videoId/save') : _dio.delete('/v1/videos/$videoId/save'));
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) throw const NotFoundException();
      rethrow;
    }
  }

  Future<VideoListPage> savedVideos({String? cursor}) async => _listed(await _get('/v1/me/saved-videos', {'cursor': ?cursor}));

  Future<VideoListPage> watchHistory({String? cursor}) async => _listed(await _get('/v1/me/history', {'cursor': ?cursor}));

  Future<WatchTime> watchTime(int days, int tzOffsetMinutes) async =>
      watchTimeFromJson(await _get('/v1/me/watch-time', {'days': '$days', 'tz_offset': '$tzOffsetMinutes'}));

  Future<List<ChannelWord>> channelWords(String channelId, {int limit = 6}) async {
    final j = await _get('/v1/channels/$channelId/words', {'limit': '$limit'});
    return [for (final w in (j['words'] as List? ?? const [])) ChannelWord.fromJson((w as Map).cast<String, dynamic>())];
  }

  Future<ClipPage> channelClips(String channelId, {String? cursor}) async => _clipPage(await _get('/v1/channels/$channelId/clips', {'cursor': ?cursor}));
}
