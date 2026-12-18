import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/providers.dart';
import '../models/community_models.dart';
import '../models/models.dart';

/// Wave 3 calls: themed playlists, Profile > Channel vote and unavailable-video
/// reports. Both [SoloRepository] implementations (ApiRepository, StaticRepository)
/// implement it too; it is a separate interface so test fakes of [SoloRepository]
/// need not.
abstract interface class CommunityRepository {
  /// The videos of a seasonal pack's playlist.
  Future<List<VideoCard>> seasonalPlaylist(String packId);

  /// This week's channel vote. The static preview returns a read-only sample.
  Future<ChannelVoteBoard> channelVote();

  /// Suggests a channel (a link, @handle or channel id). Throws [ChannelVoteException].
  Future<SuggestResult> suggestChannel(String input);

  /// Votes for (or takes back the vote for) a suggestion. Throws [ChannelVoteException].
  Future<VoteResult> voteChannel(int suggestionId, bool vote);

  /// Tells the backend YouTube refused to play a video, so the catalog rechecks it.
  /// Best effort: never throws.
  Future<void> reportUnavailable(String videoId, UnavailableReason reason);
}

/// The [CommunityRepository] of the app's data source; null when the repository does
/// not offer one (a test fake), so features that use it simply hide.
final communityRepositoryProvider = Provider<CommunityRepository?>((ref) {
  final r = ref.watch(repositoryProvider);
  return r is CommunityRepository ? r as CommunityRepository : null;
});
