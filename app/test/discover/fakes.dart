import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/data/repository.dart';
import 'package:solo_tube/features/notifications/push_messaging.dart';
import 'package:solo_tube/models/discover_models.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/models/learning.dart';
import 'package:solo_tube/models/clip.dart';
import 'package:solo_tube/models/profile_models.dart';

import '../support/fakes.dart' show FakeAuth;

export '../support/fakes.dart' show FakeAuth;

/// A repository for search / notification tests. Only what those features use is
/// implemented; anything else fails loudly.
class FakeRepo with FollowChangeEvents implements SoloRepository {
  // Saved words / streak (wave 2): kept on the device in these tests.
  @override
  bool get syncsLearnerState => false;
  @override
  Future<WordsDelta> wordsSince(String cursor) async => WordsDelta(items: const [], cursor: cursor, hasMore: false, limit: null);
  @override
  Future<void> putWord(SavedWord w, String lang, {bool legacy = false}) async {}
  @override
  Future<void> deleteWord(String lemma) async {}
  @override
  Future<void> postReviews(List<Map<String, Object?>> reviews) async {}
  @override
  Future<StreakSnapshot> postActivity(int tzOffsetMinutes, Map<String, ActivityTotals> days) async => const StreakSnapshot(current: 0, best: 0, days: []);
  @override
  Future<void> updateSettings(Map<String, Object?> patch) async {}

  final suggestCalls = <String>[];
  final searchCalls = <String>[];
  final follows = <(String, bool)>[];
  final pushTokens = <String>[];
  final readCalls = <({List<String> ids, bool all})>[];

  /// Completers let a test decide when (and in which order) responses arrive.
  Completer<List<SearchSuggestion>>? suggestGate;
  Completer<SearchResult>? searchGate;
  SearchResult Function(String q, SearchFilter f, int? topic, String? cursor) onSearch = (q, f, t, c) => const SearchResult();
  List<InboxItem> inbox = [];
  int unread = 0;

  @override
  Future<List<SearchSuggestion>> suggest(String query) async {
    suggestCalls.add(query);
    final g = suggestGate;
    if (g != null) return g.future;
    return [SearchSuggestion(kind: 'video', id: 'v$query', text: query)];
  }

  @override
  Future<SearchResult> search(String query, {SearchFilter filter = SearchFilter.all, int? topic, String? cursor}) async {
    searchCalls.add(query);
    final g = searchGate;
    if (g != null) return g.future;
    return onSearch(query, filter, topic, cursor);
  }

  @override
  Future<void> setFollow(String channelId, bool follow) async {
    follows.add((channelId, follow));
    notifyFollowChanged(channelId, follow);
  }

  @override
  Future<List<ChannelSummary>> followedChannels() async => const [];

  @override
  Future<InboxPage> notifications({String? cursor}) async => InboxPage(inbox, null, unread);

  @override
  Future<int> unreadNotifications() async => unread;

  @override
  Future<void> markNotificationsRead({List<String> ids = const [], bool all = false}) async {
    readCalls.add((ids: ids, all: all));
    unread = 0;
  }

  /// The server's push settings per account (uid from [auth]), what was sent, and
  /// whether those calls fail.
  final serverSettings = <String, NotificationSettings>{};
  final settingsUpdates = <(String?, NotificationSettings)>[];
  bool settingsOffline = false;
  FakeAuth? auth;

  @override
  Future<NotificationSettings> notificationSettings() async {
    if (settingsOffline) throw Exception('offline');
    return serverSettings[auth?.current.uid] ?? const NotificationSettings();
  }

  @override
  Future<NotificationSettings> updateNotificationSettings(NotificationSettings settings) async {
    if (settingsOffline) throw Exception('offline');
    settingsUpdates.add((auth?.current.uid, settings));
    serverSettings[auth?.current.uid ?? ''] = settings;
    return settings;
  }

  @override
  Future<void> registerPushToken(String token, {required String deviceId, required String platform, required int utcOffsetMin}) async => pushTokens.add(token);

  @override
  Future<void> sendEvents(String batchId, List<Map<String, Object?>> events) async {}

  // Channel page (wave 2, Profile & Channel): no words or clips unless a test says so.
  @override
  Future<List<ChannelWord>> channelWords(String channelId, {int limit = 6}) async => const [];
  @override
  Future<ClipPage> channelClips(String channelId, {String? cursor}) async => const ClipPage([], null);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('FakeRepo: ${invocation.memberName}');
}

/// Push without Firebase: permission and taps are driven by the test.
class FakePush implements PushMessaging {
  FakePush({this.supported = true, this.permitted = false, this.grant = true});
  @override
  final bool supported;
  bool permitted, grant;
  int requests = 0;
  final tokenRefreshes = StreamController<String>.broadcast();
  final foregrounds = StreamController<Map<String, String>>.broadcast();
  final opens = StreamController<Map<String, String>>.broadcast();
  Map<String, String>? initial;

  @override
  Future<bool> hasPermission() async => permitted;
  @override
  Future<bool> requestPermission() async {
    requests++;
    permitted = grant;
    return grant;
  }

  @override
  Future<String?> token() async => 'token-${'x' * 24}';
  @override
  Stream<String> get tokenRefresh => tokenRefreshes.stream;
  @override
  Stream<Map<String, String>> get foreground => foregrounds.stream;
  @override
  Stream<Map<String, String>> get opened => opens.stream;
  @override
  Future<Map<String, String>?> initialMessage() async => initial;
  int settingsOpened = 0;
  @override
  Future<bool> openSettings() async {
    settingsOpened++;
    return true;
  }
}

Future<LocalStore> memoryStore([Map<String, Object> values = const {}]) async {
  SharedPreferences.setMockInitialValues(values);
  return LocalStore.open();
}

ProviderContainer discoverContainer(LocalStore local, SoloRepository repo, {PushMessaging? push, FakeAuth? auth}) {
  final a = auth ?? FakeAuth();
  if (repo is FakeRepo) repo.auth = a;
  final c = ProviderContainer(
    overrides: [
      localStoreProvider.overrideWithValue(local),
      repositoryProvider.overrideWithValue(repo),
      authServiceProvider.overrideWithValue(a),
      if (push != null) pushMessagingProvider.overrideWithValue(push),
    ],
  );
  return c;
}

VideoCard card(String id, {String channel = 'UCaaaaaaaaaaaaaaaaaaaaaa', String title = 'A video', double level = 5}) => VideoCard(
  id: id,
  title: title,
  thumbnailUrl: '',
  durationSec: 300,
  publishedAt: DateTime.utc(2026, 12, 1),
  level: level,
  topicIds: const [1],
  channel: ChannelRef(id: channel, title: 'City Diaries', thumbnailUrl: ''),
);

InboxItem inboxItem(String id, {bool read = false, DateTime? at}) => InboxItem(
  id: id,
  kind: 'new_video',
  createdAt: at ?? DateTime.now(),
  read: read,
  channel: const ChannelRef(id: 'UCaaaaaaaaaaaaaaaaaaaaaa', title: 'City Diaries', thumbnailUrl: ''),
  video: card('vid$id'.padRight(11, '0').substring(0, 11), title: 'Video $id'),
);
