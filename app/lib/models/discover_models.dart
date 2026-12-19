import 'level.dart';
import 'models.dart';

// Search, channels and new-video notifications (wave 2).

double _d(Object? v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
int _i(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;

/// How long an upload counts as "new": older ones are a channel's "latest video",
/// never news (QA round 5, iPhone L2).
const newVideoWindow = Duration(days: 30);

/// Whether a video published at [publishedAt] is still news at [now].
bool isNewVideo(DateTime publishedAt, {DateTime? now}) => (now ?? DateTime.now()).difference(publishedAt) < newVideoWindow;

/// A channel as listed in search, the channel page and "Channels you follow".
class ChannelSummary {
  const ChannelSummary({
    required this.id,
    required this.title,
    required this.thumbnailUrl,
    this.description = '',
    this.subscriberCount = 0,
    this.videoCount = 0,
    this.levelMin = 0,
    this.levelMax = 0,
    this.topicId,
    this.latestVideoAt,
    this.following = false,
    this.muted = false,
    this.learnerCount = 0,
  });

  final String id, title, thumbnailUrl, description;
  final int subscriberCount, videoCount;

  /// Learners following the channel on Solo Tube (channel page only).
  final int learnerCount;
  final double levelMin, levelMax;
  final int? topicId;
  final DateTime? latestVideoAt;
  final bool following, muted;

  ChannelRef get ref => ChannelRef(id: id, title: title, thumbnailUrl: thumbnailUrl);

  String get topicName => topicId == null ? '' : Topic.nameOf(topicId!);

  /// "B1–B2" (or "B1" when all videos sit in one band); empty without videos.
  String get levelRange {
    if (videoCount == 0) return '';
    final a = cefrOf(levelMin), b = cefrOf(levelMax);
    return a == b ? a : '$a–$b';
  }

  factory ChannelSummary.fromJson(Map<String, dynamic> j) => ChannelSummary(
    id: j['id'] as String? ?? '',
    title: j['title'] as String? ?? '',
    thumbnailUrl: j['thumbnail_url'] as String? ?? '',
    description: j['description'] as String? ?? '',
    subscriberCount: _i(j['subscriber_count']),
    videoCount: _i(j['video_count']),
    levelMin: _d(j['level_min']),
    levelMax: _d(j['level_max']),
    topicId: j['topic_id'] == null ? null : _i(j['topic_id']),
    latestVideoAt: DateTime.tryParse(j['latest_video_at'] as String? ?? ''),
    following: j['following'] == true,
    muted: j['muted'] == true,
    learnerCount: _i(j['learner_count']),
  );

  ChannelSummary copyWith({bool? following, bool? muted}) => ChannelSummary(
    id: id,
    title: title,
    thumbnailUrl: thumbnailUrl,
    description: description,
    subscriberCount: subscriberCount,
    videoCount: videoCount,
    levelMin: levelMin,
    levelMax: levelMax,
    topicId: topicId,
    latestVideoAt: latestVideoAt,
    following: following ?? this.following,
    muted: muted ?? this.muted,
    learnerCount: learnerCount,
  );
}

/// Search tabs from the design: All, Videos, Channels, My level.
enum SearchFilter { all, videos, channels, myLevel }

extension SearchFilterX on SearchFilter {
  String get label => switch (this) {
    SearchFilter.all => 'All',
    SearchFilter.videos => 'Videos',
    SearchFilter.channels => 'Channels',
    SearchFilter.myLevel => 'My level',
  };
}

class SearchResult {
  const SearchResult({this.videos = const [], this.channels = const [], this.nextCursor, this.matchedAnyWord = false, this.spokenMatches = const {}});
  final List<VideoCard> videos;
  final List<ChannelSummary> channels;
  final String? nextCursor;

  /// No video had every word, so results match some of them.
  final bool matchedAnyWord;

  /// Ids of videos found only through what is said in them (their subtitles), not
  /// their title, channel or description: the results say so.
  final Set<String> spokenMatches;

  bool get isEmpty => videos.isEmpty && channels.isEmpty;
}

/// One typeahead entry: opens the video or channel directly.
class SearchSuggestion {
  const SearchSuggestion({required this.kind, required this.id, required this.text});
  final String kind, id, text;
  bool get isChannel => kind == 'channel';

  factory SearchSuggestion.fromJson(Map<String, dynamic> j) =>
      SearchSuggestion(kind: j['kind'] as String? ?? 'video', id: j['id'] as String? ?? '', text: j['text'] as String? ?? '');
}

/// A notification in the in-app inbox.
class InboxItem {
  const InboxItem({required this.id, required this.kind, required this.createdAt, required this.read, required this.channel, this.video});
  final String id, kind;
  final DateTime createdAt;
  final bool read;
  final ChannelRef channel;
  final VideoCard? video;

  InboxItem asRead() => InboxItem(id: id, kind: kind, createdAt: createdAt, read: true, channel: channel, video: video);

  factory InboxItem.fromJson(Map<String, dynamic> j) {
    final v = j['video'];
    return InboxItem(
      id: '${j['id']}',
      kind: j['kind'] as String? ?? 'new_video',
      createdAt: DateTime.tryParse(j['created_at'] as String? ?? '') ?? DateTime.now(),
      read: j['read'] == true,
      channel: ChannelRef.fromJson((j['channel'] as Map?)?.cast<String, dynamic>() ?? const {}),
      video: v == null ? null : VideoCard.fromJson((v as Map).cast<String, dynamic>()),
    );
  }
}

class InboxPage {
  const InboxPage(this.items, this.nextCursor, this.unreadCount);
  final List<InboxItem> items;
  final String? nextCursor;
  final int unreadCount;
}

/// Push settings. Active hours are minutes after local midnight.
class NotificationSettings {
  const NotificationSettings({this.enabled = true, this.activeStartMin = 8 * 60, this.activeEndMin = 22 * 60});
  final bool enabled;
  final int activeStartMin, activeEndMin;

  NotificationSettings copyWith({bool? enabled, int? activeStartMin, int? activeEndMin}) => NotificationSettings(
    enabled: enabled ?? this.enabled,
    activeStartMin: activeStartMin ?? this.activeStartMin,
    activeEndMin: activeEndMin ?? this.activeEndMin,
  );

  factory NotificationSettings.fromJson(Map<String, dynamic> j) => NotificationSettings(
    enabled: j['enabled'] != false,
    activeStartMin: j['active_start_min'] == null ? 8 * 60 : _i(j['active_start_min']),
    activeEndMin: j['active_end_min'] == null ? 22 * 60 : _i(j['active_end_min']),
  );

  Map<String, dynamic> toJson() => {'enabled': enabled, 'active_start_min': activeStartMin, 'active_end_min': activeEndMin};

  /// "8:00–22:00"
  String get hoursLabel => '${clockLabel(activeStartMin)}–${clockLabel(activeEndMin)}';

  static String clockLabel(int min) => '${min ~/ 60}:${(min % 60).toString().padLeft(2, '0')}';
}

/// Channel videos ordering on the channel page.
enum ChannelSort { latest, easiest }
