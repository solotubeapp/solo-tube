import 'dart:async';

import '../models/clip.dart';
import '../models/discover_models.dart';
import '../models/explain_dictation.dart';
import '../models/learning.dart';
import '../models/models.dart';
import '../models/premium.dart';
import '../models/profile_models.dart';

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
/// Why DELETE /v1/me failed, as the server says (ApiRepository.deleteAccount).
/// Network errors stay [DioException]s.
enum AccountDeletionFailure {
  /// 409 apple_reauth_required: the account uses Sign in with Apple; send a fresh
  /// authorization code (App Store guideline 5.1.1(v)). Nothing was deleted.
  appleReauthRequired,

  /// 400 apple_code_invalid: Apple refused the code (expired or used). Nothing was deleted.
  appleCodeInvalid,

  /// 502 apple_revoke_failed: Apple could not be reached. Nothing was deleted.
  appleRevokeFailed,

  /// 500 delete_failed: our data could not be deleted.
  deleteFailed,

  /// 502 auth_delete_failed: the data is gone but the sign-in account is not; a retry
  /// with the same sign-in finishes it.
  signInDeleteFailed,
}

class AccountDeletionException implements Exception {
  const AccountDeletionException(this.failure);
  final AccountDeletionFailure failure;
  @override
  String toString() => 'AccountDeletionException(${failure.name})';
}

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

  /// A dictionary entry outside the word sheet (dictation's missed word). The server
  /// counts it toward the Free daily translations like a tap (a word already translated
  /// today is free). With [audioOnly] (pronunciation) it does not count, and the entry
  /// comes without its translation (meaning, definition, tip).
  Future<DictEntry> lookup(String word, String lang, {bool audioOnly = false});

  /// Sends a batch of behaviour events. A retried batch keeps its [batchId].
  Future<void> sendEvents(String batchId, List<Map<String, Object?>> events);
  Future<void> mergeGuest(String guestToken);

  /// Deletes the account and everything in it. [appleAuthorizationCode]: a fresh Sign in
  /// with Apple code, needed when the account uses Apple (see [AccountDeletionFailure]).
  /// Throws [AccountDeletionException] for the failures the server names.
  Future<void> deleteAccount({String? appleAuthorizationCode});

  // Wave 2: saved words, flashcards, streak --------------------------------------
  // The app keeps these on the device first (offline-first) and syncs them through
  // the calls below when [syncsLearnerState]; the static preview keeps them local.

  /// False when there is no backend: learner state then stays on the device.
  bool get syncsLearnerState;

  /// Words changed after [cursor] ('0' = everything), tombstones included.
  Future<WordsDelta> wordsSince(String cursor);

  /// Saves (or refreshes) a word. Throws [WordLimitException] when the Free list is full.
  /// [legacy] marks the one-time upload of a word saved before sync existed, which a
  /// Free account keeps even past the cap.
  Future<void> putWord(SavedWord w, String lang, {bool legacy = false});
  Future<void> deleteWord(String lemma);

  /// Flashcard answers with client-generated ids (resending is safe).
  Future<void> postReviews(List<Map<String, Object?>> reviews);

  /// Daily activity totals (keys YYYY-MM-DD in the learner's time zone).
  Future<StreakSnapshot> postActivity(int tzOffsetMinutes, Map<String, ActivityTotals> days);

  /// Mirrors app preferences to the account settings.
  Future<void> updateSettings(Map<String, Object?> patch);

  // Dictation + AI explain (wave 2) -------------------------------------------

  /// Videos the learner watched recently (dictation sentences come from them).
  Future<List<VideoCard>> dictationSources();

  /// Sentences finished on [day] (local date, YYYY-MM-DD) as the server counts them.
  Future<DictationDay> dictationToday(String day);

  /// Records a finished sentence ([key] = videoId:cue). Resending the same key is
  /// harmless. Throws [DictationLimitException] when today's Free sentences are used up.
  Future<DictationDay> dictationDone(String day, String key, int correct, int total);

  Future<ExplainQuota> explainQuota();

  /// Explains the line [cue] (or the line starting at [at] seconds) of a video.
  /// Retries reuse [idempotencyKey]. Throws [ExplainException].
  Future<ExplainResult> explain({required String videoId, int? cue, double? at, String focus = '', required String lang, required String idempotencyKey});

  /// Asks a follow-up question about explanation [id]. Throws [ExplainException].
  /// [focus] is the word whose answer is on screen (the session's [ExplainResult.focus]):
  /// the question is asked about that answer, and the result shows it again.
  Future<ExplainResult> explainFollowup(String id, String question, String idempotencyKey, {String focus = ''});

  // Clips (wave 2) -----------------------------------------------------------
  /// One page of the Clips tab.
  Future<ClipPage> clipsFeed(ClipTab tab, {String? cursor});

  /// Adds or removes a saved clip (idempotent; the app writes locally first).
  Future<void> saveClip(String clipId, bool saved);

  /// The learner's saved clips, most recently saved first.
  Future<ClipPage> savedClips({String? cursor});

  /// One clip, for a shared `/clip/<id>` link (wave 3). Throws [NotFoundException]
  /// when the clip is gone.
  Future<Clip> clip(String id);

  // Search, channels & new-video notifications (wave 2) ----------------------
  Future<SearchResult> search(String query, {SearchFilter filter = SearchFilter.all, int? topic, String? cursor});
  Future<List<SearchSuggestion>> suggest(String query);
  Future<ChannelSummary> channel(String id);
  Future<FeedPage> channelVideos(String id, {ChannelSort sort = ChannelSort.latest, String? cursor});
  Future<List<ChannelSummary>> followedChannels();
  Future<void> setChannelMuted(String channelId, bool muted);
  Future<InboxPage> notifications({String? cursor});
  Future<int> unreadNotifications();
  Future<void> markNotificationsRead({List<String> ids = const [], bool all = false});
  Future<NotificationSettings> notificationSettings();
  Future<NotificationSettings> updateNotificationSettings(NotificationSettings settings);

  /// Registers this install's push token ([deviceId] identifies the install).
  Future<void> registerPushToken(String token, {required String deviceId, required String platform, required int utcOffsetMin});
  Future<void> deletePushToken(String deviceId);

  /// Every successful follow / unfollow, wherever it was made (player, channel page,
  /// search), so the app can refresh feeds and offer notifications.
  Stream<(String channelId, bool follow)> get followChanges;

  // Profile & Channel pages (wave 2, QA #10) ----------------------------------

  /// Adds or removes a video from "Save for later" (idempotent; the app writes
  /// locally first). Throws [NotFoundException] for a video that is gone.
  Future<void> saveVideo(String videoId, bool saved);

  /// The account's saved videos, most recently saved first ([VideoListPage.total] on
  /// the first page). The static preview keeps them on the device only.
  Future<VideoListPage> savedVideos({String? cursor});

  /// Videos the learner watched, most recently watched first.
  Future<VideoListPage> watchHistory({String? cursor});

  /// Seconds watched on each of the last [days] local days, across devices. Empty
  /// when there is no backend (the device's own totals are the whole story).
  Future<WatchTime> watchTime(int days, int tzOffsetMinutes);

  /// Words the channel's videos use often, suited to the learner's level.
  Future<List<ChannelWord>> channelWords(String channelId, {int limit = 6});

  /// A channel's clips: newest video first, each video's clips in order.
  Future<ClipPage> channelClips(String channelId, {String? cursor});

  // Premium, In-App Purchase, Free limits, devices (wave 3) --------------------

  /// The plan as it applies on this device. The static preview is always Free.
  Future<Entitlement> entitlement();

  /// Sends a store purchase for the server to verify and link to the account; the app
  /// finishes the store transaction only after this returns. Throws
  /// [PurchaseRejectedException] when the server refuses it for good.
  Future<Entitlement> verifyPurchase(PurchaseProof proof);

  /// The account's Premium devices.
  Future<DeviceList> devices();

  /// Uses Premium on this device again when a slot is free; throws [DeviceLimitException].
  Future<Entitlement> claimDevice();

  /// Signs [deviceId] out of Premium; with [claim] this device takes its slot. Throws
  /// [DeviceRemovalLimitException] past 3 removals in 30 days.
  Future<DeviceList> removeDevice(String deviceId, {bool claim = false});

  /// A tap-translation of [word]: counts toward today's Free translations. Throws
  /// [TranslateLimitException] when they (and the bonus) are used up.
  Future<TranslateResult> translate(String word, String lang);

  /// Today's Free translations.
  Future<TranslationQuota> translationQuota();

  /// Premium detailed stats for the last [days] local days. Throws
  /// [PremiumRequiredException] for a Free account.
  Future<LearningStats> stats(int days, int tzOffsetMinutes);
}

/// Implements [SoloRepository.followChanges]; call [notifyFollowChanged] after a follow
/// was saved.
mixin FollowChangeEvents {
  final _followChanges = StreamController<(String, bool)>.broadcast();
  Stream<(String channelId, bool follow)> get followChanges => _followChanges.stream;
  void notifyFollowChanged(String channelId, bool follow) => _followChanges.add((channelId, follow));
}
