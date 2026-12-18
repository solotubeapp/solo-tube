import '../models/learning.dart';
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

  // Wave 2: saved words, flashcards, streak --------------------------------------
  // The app keeps these on the device first (offline-first) and syncs them through
  // the calls below when [syncsLearnerState]; the static preview keeps them local.

  /// False when there is no backend: learner state then stays on the device.
  bool get syncsLearnerState;

  /// Words changed after [cursor] ('0' = everything), tombstones included.
  Future<WordsDelta> wordsSince(String cursor);

  /// Saves (or refreshes) a word. Throws [WordLimitException] when the Free list is full.
  Future<void> putWord(SavedWord w, String lang);
  Future<void> deleteWord(String lemma);

  /// Flashcard answers with client-generated ids (resending is safe).
  Future<void> postReviews(List<Map<String, Object?>> reviews);

  /// Daily activity totals (keys YYYY-MM-DD in the learner's time zone).
  Future<StreakSnapshot> postActivity(int tzOffsetMinutes, Map<String, ActivityTotals> days);

  /// Mirrors app preferences to the account settings.
  Future<void> updateSettings(Map<String, Object?> patch);
}
