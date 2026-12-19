import 'models.dart';

double _d(Object? v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
int _i(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;

/// Tabs of the Clips screen.
enum ClipTab { forYou, following }

extension ClipTabX on ClipTab {
  String get path => switch (this) {
    ClipTab.forYou => 'for_you',
    ClipTab.following => 'following',
  };
  String get label => switch (this) {
    ClipTab.forYou => 'For You',
    ClipTab.following => 'Following',
  };
}

/// A 20-60 s moment cut from a long video (16:9, played through the YouTube player
/// between [startSec] and [endSec]). [firstCue]..[lastCue] are subtitle cue ids
/// (the "i" of each cue), inclusive.
class Clip {
  const Clip({
    required this.id,
    required this.videoId,
    required this.startSec,
    required this.endSec,
    required this.firstCue,
    required this.lastCue,
    required this.title,
    required this.level,
    required this.quality,
    required this.video,
    this.following = false,
    this.saved = false,
    this.popularity = 0,
    this.topicWeights = const {},
    this.savedAt,
  });

  final String id, videoId, title;
  final double startSec, endSec, level, quality, popularity;
  final int firstCue, lastCue;
  final VideoCard video;
  final bool following, saved;
  final Map<int, double> topicWeights; // static snapshot only (on-device ranking)
  final DateTime? savedAt;

  double get duration => endSec - startSec;
  ChannelRef get channel => video.channel;

  factory Clip.fromJson(Map<String, dynamic> j) => Clip(
    id: j['id'] as String,
    videoId: j['video_id'] as String,
    startSec: _d(j['start_sec']),
    endSec: _d(j['end_sec']),
    firstCue: _i(j['first_cue']),
    lastCue: _i(j['last_cue']),
    title: j['title'] as String? ?? '',
    level: _d(j['level'] ?? 5),
    quality: _d(j['quality'] ?? 0.5),
    video: VideoCard.fromJson((j['video'] as Map).cast<String, dynamic>()),
    following: j['following'] == true,
    saved: j['saved'] == true,
    popularity: _d(j['popularity']),
    topicWeights: {for (final e in ((j['topic_weights'] as Map?) ?? const {}).entries) int.parse('${e.key}'): _d(e.value)},
    savedAt: DateTime.tryParse(j['saved_at'] as String? ?? ''),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'video_id': videoId,
    'start_sec': startSec,
    'end_sec': endSec,
    'first_cue': firstCue,
    'last_cue': lastCue,
    'title': title,
    'level': level,
    'quality': quality,
    'video': video.toJson(),
    'following': following,
    'saved': saved,
    'popularity': popularity,
    if (topicWeights.isNotEmpty) 'topic_weights': {for (final e in topicWeights.entries) '${e.key}': e.value},
    if (savedAt != null) 'saved_at': savedAt!.toIso8601String(),
  };

  Clip copyWith({bool? following, bool? saved, DateTime? savedAt}) => Clip(
    id: id,
    videoId: videoId,
    startSec: startSec,
    endSec: endSec,
    firstCue: firstCue,
    lastCue: lastCue,
    title: title,
    level: level,
    quality: quality,
    video: video,
    following: following ?? this.following,
    saved: saved ?? this.saved,
    popularity: popularity,
    topicWeights: topicWeights,
    savedAt: savedAt ?? this.savedAt,
  );
}

/// A page of clips.
class ClipPage {
  const ClipPage(this.items, this.nextCursor, {this.requestId});
  final List<Clip> items;
  final String? nextCursor;
  final String? requestId;
}
