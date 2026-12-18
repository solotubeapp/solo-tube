import 'models.dart';

// Profile and Channel pages (wave 2, QA #10).

int _i(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;

/// A video in the learner's own list (saved videos, watch history) with the time it was
/// saved or last watched.
class ListedVideo {
  const ListedVideo(this.video, this.at);
  final VideoCard video;
  final DateTime at;

  factory ListedVideo.fromJson(Map<String, dynamic> j) =>
      ListedVideo(VideoCard.fromJson(j), DateTime.tryParse(j['at'] as String? ?? '')?.toLocal() ?? DateTime.fromMillisecondsSinceEpoch(0));

  Map<String, dynamic> toJson() => {...video.toJson(), 'at': at.toUtc().toIso8601String()};
}

/// One page of saved videos or history. [total] is the size of the whole list when the
/// source knows it (first page of saved videos).
class VideoListPage {
  const VideoListPage(this.items, this.nextCursor, {this.total});
  final List<ListedVideo> items;
  final String? nextCursor;
  final int? total;
}

/// A word a channel's videos use often, with its meaning in the learner's language
/// (empty when the dictionary has none yet).
class ChannelWord {
  const ChannelWord(this.lemma, this.meaning);
  final String lemma, meaning;

  factory ChannelWord.fromJson(Map<String, dynamic> j) => ChannelWord(j['lemma'] as String? ?? '', j['meaning'] as String? ?? '');
}

/// Seconds watched per local day (YYYY-MM-DD).
typedef WatchTime = Map<String, int>;

WatchTime watchTimeFromJson(Map<String, dynamic> j) => {for (final d in (j['days'] as List? ?? const [])) (d as Map)['day'] as String: _i(d['watch_sec'])};
