import '../../models/clip.dart';
import '../../models/models.dart';
import '../../widgets/common.dart';

/// The subtitle lines of one clip and which of them plays at a position. Pure logic,
/// unit-tested without a player.
class ClipWindow {
  ClipWindow(this.clip, List<Cue> track)
    : cues = [
        for (final c in track)
          if (c.index >= clip.firstCue && c.index <= clip.lastCue) c,
      ];

  final Clip clip;

  /// The clip's cues in playback order.
  final List<Cue> cues;

  bool get isEmpty => cues.isEmpty;

  /// Index into [cues] of the line at [t]. Before the first cue (the clip is cued at
  /// its start, a few ms early) the first line shows; in a gap the previous line stays,
  /// so the text does not flicker during short pauses.
  int indexAt(double t) {
    if (cues.isEmpty) return -1;
    if (t < cues.first.start) return 0;
    var lo = 0, hi = cues.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (cues[mid].start <= t) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  /// Previous, current and next line at [t] (the previous and next lines are shown
  /// dimmed around the current one; none outside the clip).
  ({Cue? prev, Cue? current, Cue? next}) linesAt(double t) {
    final i = indexAt(t);
    if (i < 0) return (prev: null, current: null, next: null);
    return (prev: i > 0 ? cues[i - 1] : null, current: cues[i], next: i + 1 < cues.length ? cues[i + 1] : null);
  }

  /// Seconds into the clip at [t], within 0..duration.
  double elapsed(double t) => (t - clip.startSec).clamp(0.0, clip.duration).toDouble();

  /// Share of the clip played at [t], 0..1.
  double progress(double t) => clip.duration <= 0 ? 0 : elapsed(t) / clip.duration;
}

/// "Clip · 0:18 / 0:42"
String clipChipLabel(double elapsed, double duration) => 'Clip · ${formatDuration(elapsed)} / ${formatDuration(duration)}';

/// One behaviour event of a clip (sent through the events pipeline; the server ranks
/// clips with them).
class ClipEvent {
  const ClipEvent(this.type, [this.props = const {}]);
  final String type;
  final Map<String, Object?> props;

  @override
  String toString() => 'ClipEvent($type, $props)';
}

/// Turns playback ticks of one clip into engagement events and loop decisions:
/// clip_view once the learner has watched [viewAfterSec] seconds, clip_complete the
/// first time the clip reaches its end, clip_replay when they replay it on purpose,
/// clip_skip when they leave a viewed clip before half of it. Pure logic.
class ClipEngagement {
  ClipEngagement(this.clip);

  final Clip clip;

  static const viewAfterSec = 1.5;

  /// Seconds before the end where the clip counts as finished and loops: the
  /// position arrives every ~100 ms, so waiting for the exact end would let the next
  /// sentence of the video start.
  static const endSlack = 0.15;

  double watched = 0;
  bool viewed = false, completed = false;
  int loops = 0;
  double? _last;

  /// Whether the clip should jump back to its start at [t].
  bool reachedEnd(double t) => t >= clip.endSec - endSlack;

  /// Feeds one position tick. Returns the events it produced.
  List<ClipEvent> onTick(double t, {required bool playing}) {
    final out = <ClipEvent>[];
    if (playing && _last != null) {
      final dt = t - _last!;
      if (dt > 0 && dt < 2) watched += dt; // seeks and loops are not watching time
    }
    _last = t;
    if (playing && !viewed && watched >= viewAfterSec) {
      viewed = true;
      out.add(const ClipEvent('clip_view'));
    }
    if (playing && reachedEnd(t)) {
      loops++;
      if (!completed) {
        completed = true;
        out.add(ClipEvent('clip_complete', {'watched_sec': _round(watched)}));
      }
    }
    return out;
  }

  /// The position jumped (loop, replay, seek): the next tick starts a new interval.
  void onSeek() => _last = null;

  /// The learner tapped replay.
  ClipEvent onReplay() {
    _last = null;
    return ClipEvent('clip_replay', {'at_sec': _round(watched)});
  }

  /// The learner moved to another clip. A viewed clip left before half of it is a skip.
  ClipEvent? onLeave() {
    _last = null;
    if (viewed && !completed && watched < clip.duration / 2) {
      return ClipEvent('clip_skip', {'watched_sec': _round(watched)});
    }
    return null;
  }

  static double _round(double x) => (x * 10).roundToDouble() / 10;
}
