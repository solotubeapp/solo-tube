import '../models/clip.dart';
import '../models/models.dart';

enum FeedTab { forYou, following, trending }

extension FeedTabX on FeedTab {
  String get path => switch (this) {
    FeedTab.forYou => 'for_you',
    FeedTab.following => 'following',
    FeedTab.trending => 'trending',
  };
  String get label => switch (this) {
    FeedTab.forYou => 'For You',
    FeedTab.following => 'Following',
    FeedTab.trending => 'Trending',
  };
}

class NotFoundException implements Exception {
  const NotFoundException([this.message = 'not found']);
  final String message;
  @override
  String toString() => message;
}

/// Everything the app reads or writes. Two implementations: the Go API, and a
/// static snapshot (web preview without a backend).
abstract interface class SoloRepository {
  Future<UserProfile> me();
  Future<UserProfile> updateProfile({String? nativeLang, double? level, List<int>? topics, bool onboarded = false});
  Future<FeedPage> feed(FeedTab tab, {String? cursor});
  Future<VideoCard?> continueWatching();
  Future<VideoDetail> video(String id);
  Future<List<VideoCard>> related(String id);
  Future<List<Cue>> subtitles(String id, String lang);
  Future<void> saveProgress(String id, double positionSec, int durationSec, {double watchedDelta = 0});
  Future<void> setFollow(String channelId, bool follow);
  Future<DictEntry> lookup(String word, String lang);

  /// Sends a batch of behaviour events. A retried batch keeps its [batchId].
  Future<void> sendEvents(String batchId, List<Map<String, Object?>> events);
  Future<void> mergeGuest(String guestToken);
  Future<void> deleteAccount();

  // Clips (wave 2) -----------------------------------------------------------
  /// One page of the Clips tab.
  Future<ClipPage> clipsFeed(ClipTab tab, {String? cursor});

  /// Adds or removes a saved clip (idempotent; the app writes locally first).
  Future<void> saveClip(String clipId, bool saved);

  /// The learner's saved clips, most recently saved first.
  Future<ClipPage> savedClips({String? cursor});
}
