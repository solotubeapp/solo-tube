part of 'api_repository.dart';

/// Wave 3 against the Go API: themed playlists (public, cacheable), the channel vote
/// and unavailable-video reports.
mixin _ApiCommunity {
  Dio get _dio;
  Future<Map<String, dynamic>> _get(String path, [Map<String, dynamic>? q]); // ignore: unused_element_parameter

  Future<List<VideoCard>> seasonalPlaylist(String packId) async {
    final j = await _get('/v1/config/theme/$packId/playlist');
    return [for (final v in (j['items'] as List? ?? const [])) VideoCard.fromJson((v as Map).cast<String, dynamic>())];
  }

  Future<ChannelVoteBoard> channelVote() async => ChannelVoteBoard.fromJson(await _get('/v1/channel-vote'));

  /// Turns an API error into a [ChannelVoteException] with the server's message.
  Never _voteError(DioException e) {
    final body = e.response?.data;
    final err = body is Map ? body['error'] : null;
    if (err is Map && err['code'] is String) {
      throw ChannelVoteException(err['code'] as String, err['message'] as String? ?? "Couldn't send. Please try again.");
    }
    if (e.response?.statusCode == 429) throw const ChannelVoteException('rate_limited', 'Too many tries. Please wait a little.');
    throw e;
  }

  Future<SuggestResult> suggestChannel(String input) async {
    try {
      final r = await _dio.post<Map<String, dynamic>>('/v1/channel-vote/suggestions', data: {'input': input});
      final j = r.data ?? const {};
      return SuggestResult(suggestion: ChannelSuggestion.fromJson((j['suggestion'] as Map).cast<String, dynamic>()), existing: j['existing'] == true);
    } on DioException catch (e) {
      _voteError(e);
    }
  }

  Future<VoteResult> voteChannel(int suggestionId, bool vote) async {
    try {
      final path = '/v1/channel-vote/suggestions/$suggestionId/vote';
      final r = await (vote ? _dio.put<Map<String, dynamic>>(path) : _dio.delete<Map<String, dynamic>>(path));
      return VoteResult.fromJson(r.data ?? const {});
    } on DioException catch (e) {
      _voteError(e);
    }
  }

  Future<void> reportUnavailable(String videoId, UnavailableReason reason) async {
    try {
      await _dio.post<void>('/v1/videos/$videoId/unavailable', data: {'reason': reason.wire});
    } catch (_) {
      // Best effort: the hourly metadata refresh finds removed videos anyway.
    }
  }
}
