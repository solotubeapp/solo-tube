import 'dart:math' as math;

import '../models/clip.dart';

/// On-device version of the server's clip ranking (backend/internal/feed/clips.go),
/// used by the static web preview: the Home score (topic match, level fit slightly
/// above the learner, freshness, popularity, follows) blended with the clip's
/// quality; recently seen clips go last; then the list is spread so the same video
/// never plays twice in a row and one channel at most twice in a row.
List<Clip> rankClips(
  List<Clip> clips, {
  required double level,
  required List<int> topics,
  required Set<String> follows,
  Set<String> seen = const {},
  DateTime? now,
}) {
  final t = now ?? DateTime.now();
  // Same level window as the server: ±1.5 around the learner, widened to ±4 while
  // the catalog is small.
  final near = clips.where((c) => (c.level - level).abs() <= 1.5).toList();
  final pool = near.length >= 60 ? near : clips.where((c) => (c.level - level).abs() <= 4).toList();
  final scored = [for (final c in pool) (c, clipScore(c, level: level, topics: topics, follows: follows, seen: seen.contains(c.id), now: t))]
    ..sort((a, b) => b.$2.compareTo(a.$2));
  final fresh = [
    for (final s in scored)
      if (!seen.contains(s.$1.id)) s.$1,
  ];
  final old = [
    for (final s in scored)
      if (seen.contains(s.$1.id)) s.$1,
  ];
  return [...spreadClips(fresh), ...spreadClips(old)];
}

/// Score of one clip (0..1 for an unseen clip; a seen one loses 1).
double clipScore(Clip c, {required double level, required List<int> topics, required Set<String> follows, bool seen = false, required DateTime now}) {
  final topic = math.min(1.0, c.topicWeights.entries.where((e) => topics.contains(e.key)).fold<double>(0, (a, e) => a + e.value));
  final fit = math.max(0.0, 1 - (c.level - (level + 0.3)).abs() / 1.5);
  final ageDays = math.max(0.0, now.difference(c.video.publishedAt ?? now).inHours / 24);
  final fresh = math.exp(-ageDays / 30);
  final follow = follows.contains(c.channel.id) ? 1.0 : 0.0;
  // Server weights: topic .30, level .25, sim .15 (clips have none), fresh .12, pop .10, follow .08.
  final video = (0.30 * topic + 0.25 * fit + 0.12 * fresh + 0.10 * c.popularity + 0.08 * follow) / 0.85;
  return 0.8 * video + 0.2 * c.quality - (seen ? 1 : 0);
}

/// Greedy spread: the best remaining clip that neither repeats the previous clip's
/// video nor makes a run of three from one channel; the video rule alone when no
/// clip meets both; the best clip when even that fails.
List<Clip> spreadClips(List<Clip> ranked) {
  final out = <Clip>[];
  final pending = [...ranked];
  while (pending.isNotEmpty) {
    var pick = 0;
    if (out.isNotEmpty) {
      final n = out.length;
      bool newVideo(Clip c) => c.videoId != out[n - 1].videoId;
      bool channelOk(Clip c) => n < 2 || c.channel.id != out[n - 1].channel.id || c.channel.id != out[n - 2].channel.id;
      pick = pending.indexWhere((c) => newVideo(c) && channelOk(c));
      if (pick < 0) pick = math.max(0, pending.indexWhere(newVideo));
    }
    out.add(pending.removeAt(pick));
  }
  return out;
}

/// Following tab order: newest video first, each video's clips in playback order.
List<Clip> followingClips(List<Clip> clips, Set<String> follows) {
  final list = clips.where((c) => follows.contains(c.channel.id)).toList()
    ..sort((a, b) {
      final p = (b.video.publishedAt ?? DateTime(0)).compareTo(a.video.publishedAt ?? DateTime(0));
      if (p != 0) return p;
      final v = b.videoId.compareTo(a.videoId);
      return v != 0 ? v : a.startSec.compareTo(b.startSec);
    });
  return list;
}
