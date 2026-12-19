part of 'static_repository.dart';

/// Wave 3 in the static preview (no backend): themed playlists come from theme.json
/// and the snapshot catalog; the channel vote is a read-only sample
/// (channel_vote.json) that explains voting works in the app; nothing is reported.
mixin _StaticCommunity {
  Future<dynamic> _json(String path);
  Future<_Video> _find(String id);
  VideoCard _withProgress(VideoCard c);

  Future<List<VideoCard>> seasonalPlaylist(String packId) async {
    final j = await _json('theme.json');
    final packs = (j is Map ? j['packs'] : null) as List? ?? const [];
    final pack = packs.whereType<Map>().where((p) => p['id'] == packId).firstOrNull;
    final ids = [for (final v in ((pack?['playlist'] as Map?)?['video_ids'] as List? ?? const [])) '$v'];
    final out = <VideoCard>[];
    for (final id in ids) {
      try {
        out.add(_withProgress((await _find(id)).card));
      } on NotFoundException {
        // Not in this snapshot.
      }
    }
    return out;
  }

  Future<ChannelVoteBoard> channelVote() async {
    final j = (await _json('channel_vote.json') as Map).cast<String, dynamic>();
    // The sample runs in the current week (Monday 00:00 in Vietnam, like the server).
    final vn = DateTime.now().toUtc().add(const Duration(hours: 7));
    final monday = DateTime.utc(vn.year, vn.month, vn.day - (vn.weekday - 1)).subtract(const Duration(hours: 7));
    return ChannelVoteBoard.fromJson({
      ...j,
      'week_start': monday.toIso8601String(),
      'ends_at': monday.add(const Duration(days: 7)).toIso8601String(),
    }, readOnly: true);
  }

  static const _inApp = ChannelVoteException('static', 'Suggesting and voting work in the Solo Tube app. This preview shows a sample.');

  Future<SuggestResult> suggestChannel(String input) async => throw _inApp;

  Future<VoteResult> voteChannel(int suggestionId, bool vote) async => throw _inApp;

  Future<void> reportUnavailable(String videoId, UnavailableReason reason) async {} // no backend to tell
}
