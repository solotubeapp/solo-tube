import 'dart:async';

import '../models/discover_models.dart';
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
}

/// Implements [SoloRepository.followChanges]; call [notifyFollowChanged] after a follow
/// was saved.
mixin FollowChangeEvents {
  final _followChanges = StreamController<(String, bool)>.broadcast();
  Stream<(String channelId, bool follow)> get followChanges => _followChanges.stream;
  void notifyFollowChanged(String channelId, bool follow) => _followChanges.add((channelId, follow));
}
