part of 'api_repository.dart';

/// Search, channels and new-video notifications against the Go API (wave 2).
mixin _ApiDiscover {
  Dio get _dio;
  Future<Map<String, dynamic>> _get(String path, [Map<String, dynamic>? q]);

  List<VideoCard> _cards(Object? list) => [for (final v in (list as List? ?? const [])) VideoCard.fromJson((v as Map).cast<String, dynamic>())];

  List<ChannelSummary> _channels(Object? list) => [
    for (final c in (list as List? ?? const [])) ChannelSummary.fromJson((c as Map).cast<String, dynamic>()),
  ];

  Future<SearchResult> search(String query, {SearchFilter filter = SearchFilter.all, int? topic, String? cursor}) async {
    final j = await _get('/v1/search', {
      'q': query,
      'type': switch (filter) {
        SearchFilter.videos || SearchFilter.myLevel => 'videos',
        SearchFilter.channels => 'channels',
        SearchFilter.all => 'all',
      },
      if (filter == SearchFilter.myLevel) 'level': 'mine',
      'topic': ?topic?.toString(),
      'cursor': ?cursor,
    });
    return SearchResult(
      videos: _cards(j['videos']),
      channels: _channels(j['channels']),
      nextCursor: j['next_cursor'] as String?,
      matchedAnyWord: j['match'] == 'any',
    );
  }

  Future<List<SearchSuggestion>> suggest(String query) async {
    final j = await _get('/v1/search/suggest', {'q': query});
    return [for (final s in (j['suggestions'] as List? ?? const [])) SearchSuggestion.fromJson((s as Map).cast<String, dynamic>())];
  }

  Future<ChannelSummary> channel(String id) async => ChannelSummary.fromJson(await _get('/v1/channels/$id'));

  Future<FeedPage> channelVideos(String id, {ChannelSort sort = ChannelSort.latest, String? cursor}) async {
    final j = await _get('/v1/channels/$id/videos', {'sort': sort.name, 'cursor': ?cursor});
    return FeedPage(_cards(j['items']), j['next_cursor'] as String?);
  }

  Future<List<ChannelSummary>> followedChannels() async => _channels((await _get('/v1/me/following'))['items']);

  Future<void> setChannelMuted(String channelId, bool muted) =>
      muted ? _dio.put('/v1/channels/$channelId/mute') : _dio.delete('/v1/channels/$channelId/mute');

  Future<InboxPage> notifications({String? cursor}) async {
    final j = await _get('/v1/notifications', {'cursor': ?cursor});
    return InboxPage(
      [for (final n in (j['items'] as List? ?? const [])) InboxItem.fromJson((n as Map).cast<String, dynamic>())],
      j['next_cursor'] as String?,
      (j['unread_count'] as num?)?.toInt() ?? 0,
    );
  }

  Future<int> unreadNotifications() async => ((await _get('/v1/notifications/unread-count'))['unread_count'] as num?)?.toInt() ?? 0;

  Future<void> markNotificationsRead({List<String> ids = const [], bool all = false}) => _dio.post(
    '/v1/notifications/read',
    data: {
      if (all) 'all': true else 'ids': [for (final id in ids) int.tryParse(id) ?? 0],
    },
  );

  Future<NotificationSettings> notificationSettings() async => NotificationSettings.fromJson(await _get('/v1/me/notification-settings'));

  Future<NotificationSettings> updateNotificationSettings(NotificationSettings settings) async {
    final r = await _dio.patch<Map<String, dynamic>>(
      '/v1/me/notification-settings',
      data: {...settings.toJson(), 'utc_offset_min': DateTime.now().timeZoneOffset.inMinutes},
    );
    return NotificationSettings.fromJson(r.data ?? const {});
  }

  Future<void> registerPushToken(String token, {required String deviceId, required String platform, required int utcOffsetMin}) => _dio.put(
    '/v1/me/push-token',
    data: {'token': token, 'platform': platform, 'utc_offset_min': utcOffsetMin},
    options: Options(headers: {'X-Device-Id': deviceId}),
  );

  Future<void> deletePushToken(String deviceId) => _dio.delete('/v1/me/push-token', options: Options(headers: {'X-Device-Id': deviceId}));
}
