import 'dart:convert';
import 'dart:math' as math;

import 'package:youtube_player_iframe/youtube_player_iframe.dart';

/// One reading of the YouTube IFrame API player, taken a few times a second.
class AdSample {
  const AdSample({
    required this.at,
    required this.state,
    required this.time,
    required this.duration,
    required this.videoId,
  });

  /// Monotonic time of the reading (any fixed origin).
  final Duration at;

  /// `getPlayerState()`.
  final PlayerState state;

  /// `getCurrentTime()`, in seconds.
  final double time;

  /// `getDuration()`, in seconds; 0 while unknown.
  final double duration;

  /// `getVideoData().video_id`; empty while unknown.
  final String videoId;
}

/// Why [AdDetector] believes an ad is playing.
enum AdSignal {
  /// `getVideoData().video_id` names another video than ours.
  otherVideo,

  /// `getDuration()` is far from the catalog's `duration_sec`.
  otherDuration,

  /// The player says "playing" but the clock of our video stands still.
  frozenClock,
}

/// Tells when YouTube plays an ad in place of our video, from what the IFrame API
/// exposes. Pure: feed it [AdSample]s and our own seeks; it never calls the player.
///
/// The IFrame API has no ad event (developers.google.com/youtube/iframe_api_reference
/// documents none) and YouTube's DOM is cross-origin, so the ad is inferred from
/// three signals, any one of which is enough once it has lasted a moment:
///
/// * [AdSignal.otherVideo]: the player reports another video id. Ads served as
///   YouTube videos are reported this way.
/// * [AdSignal.otherDuration]: the player reports a duration that is not our
///   video's (the catalog's `duration_sec`, which comes from the Data API and
///   matches `getDuration()` within a second). Ads that report their own
///   duration and clock are caught this way, even with our video id.
/// * [AdSignal.frozenClock]: the player reports PLAYING while our video's
///   `getCurrentTime()` does not move. This is what an ad looks like when the
///   player keeps reporting our video's data and position.
///
/// The id and duration signals count only while the player is active (PLAYING,
/// PAUSED, BUFFERING): before the first play and at the end the mask covers the
/// whole box, and it must not be lifted on a guess.
///
/// If the catalog's duration is wrong (a video trimmed after it was catalogued),
/// the duration signal would hold forever. So when it is the only signal, the
/// player reports our id and our clock has been running for [trustPlayerAfter],
/// the detector takes the player's duration as ours and the "ad" ends.
///
/// What never counts as an ad:
/// * buffering, pausing and cueing: the clock signal only runs in PLAYING, and a
///   stall is reported as BUFFERING;
/// * our own seeks (loop, auto-pause, previous/next, the progress bar): the clock
///   signal is suspended for [seekGrace] after [noteSeek];
/// * a tab in the background: a gap between readings longer than [maxGap] restarts
///   the clock signal instead of counting as frozen time;
/// * metadata that isn't loaded yet: an empty id and a zero duration are ignored.
///
/// The ad ends on the first reading that positively shows our video again, so our
/// mask is back before YouTube's title bar for our video has time to fade in:
/// * an ad seen through its id or duration ends when the player reports our id
///   and (when the catalog knows it) our duration;
/// * an ad seen through the frozen clock ends when the clock moves in PLAYING,
///   or the player rests on our video (ENDED, CUED).
/// Without such evidence the ad state stays: lifting it early would put our
/// controls over the Skip button, keeping it a moment longer costs nothing.
class AdDetector {
  AdDetector({required this.videoId, this.expectedDuration = 0});

  /// Our video.
  final String videoId;

  /// The catalog's duration of our video in seconds; 0 while unknown.
  double expectedDuration;

  /// How long a signal must last before an ad is declared: one stray reading
  /// (a half-loaded player, a reading taken mid-switch) never flips the UI.
  static const enterAfter = Duration(milliseconds: 600);

  /// How long the clock must stand still in PLAYING before it counts as an ad.
  /// The player reports a real stall as BUFFERING within a second.
  static const frozenFor = Duration(milliseconds: 2500);

  /// After our own seek the clock may stand still or jump: no clock signal.
  static const seekGrace = Duration(seconds: 2);

  /// Readings further apart than this (tab in the background, app suspended)
  /// restart the clock signal.
  static const maxGap = Duration(milliseconds: 1500);

  /// See the class comment: no real ad runs this long with our video's id.
  static const trustPlayerAfter = Duration(seconds: 90);

  /// Durations within this many seconds (or 3 %) of the catalog's are ours.
  static const durationTolerance = 3.0;

  /// Videos shorter than this have no reliable catalog duration to compare with.
  static const _minComparableDuration = 10.0;

  bool _showing = false;
  AdSignal? _reason;
  Duration? _evidenceSince; // first reading of the current run of ad evidence
  Duration? _seekAt;
  Duration? _frozenSince;
  Duration _runningWithOurId = Duration.zero; // see trustPlayerAfter
  AdSample? _last;

  /// Whether an ad is playing now.
  bool get showing => _showing;

  /// The signal that declared the current ad, or null.
  AdSignal? get reason => _showing ? _reason : null;

  /// Whether the latest reading looks like an ad, confirmed or not. Playback rules
  /// and progress hold off while this is true, so a reading taken during an ad
  /// never moves our subtitles or loops the ad.
  bool get suspect => _showing || _evidenceSince != null;

  /// Our own seek at [at]: the clock may stand still or jump for a moment.
  void noteSeek(Duration at) {
    _seekAt = at;
    _frozenSince = null;
  }

  /// Adds a reading. Returns true when [showing] changed.
  bool add(AdSample s) {
    final prev = _last;
    _last = s;
    final signal = _signal(s, prev);

    if (!_showing) {
      if (signal == null) {
        _evidenceSince = null;
        return false;
      }
      _evidenceSince ??= s.at;
      // The clock signal has already waited frozenFor; the data signals wait enterAfter.
      if (signal == AdSignal.frozenClock || s.at - _evidenceSince! >= enterAfter) {
        _showing = true;
        _reason = signal;
        _evidenceSince = null;
        return true;
      }
      return false;
    }

    // An ad is showing: leave only on positive evidence that our video is back.
    if (signal == AdSignal.otherDuration && s.videoId == videoId && _clockRuns(s, prev)) {
      _runningWithOurId += s.at - prev!.at;
      if (_runningWithOurId >= trustPlayerAfter) {
        expectedDuration = s.duration; // the catalog was wrong
        return _end();
      }
    }
    if (signal != null || !_ourVideoIsBack(s, prev)) return false;
    return _end();
  }

  bool _end() {
    _showing = false;
    _runningWithOurId = Duration.zero;
    _reason = null;
    _frozenSince = null;
    _evidenceSince = null;
    return true;
  }

  AdSignal? _signal(AdSample s, AdSample? prev) {
    final active = s.state == PlayerState.playing || s.state == PlayerState.paused || s.state == PlayerState.buffering;
    if (active && s.videoId.isNotEmpty && s.videoId != videoId) return AdSignal.otherVideo;
    if (active && _durationDiffers(s.duration)) return AdSignal.otherDuration;
    if (_clockFrozen(s, prev)) return AdSignal.frozenClock;
    return null;
  }

  bool _durationDiffers(double d) {
    final want = expectedDuration;
    if (want < _minComparableDuration || d <= 0) return false;
    return (d - want).abs() > math.max(durationTolerance, want * 0.03);
  }

  bool _clockFrozen(AdSample s, AdSample? prev) {
    final inGrace = _seekAt != null && s.at - _seekAt! < seekGrace;
    if (prev == null ||
        inGrace ||
        s.state != PlayerState.playing ||
        prev.state != PlayerState.playing ||
        s.at - prev.at > maxGap) {
      _frozenSince = null;
      return false;
    }
    if ((s.time - prev.time).abs() > 0.02) {
      _frozenSince = null;
      return false;
    }
    _frozenSince ??= prev.at;
    return s.at - _frozenSince! >= frozenFor;
  }

  /// Positive evidence that the ad is over (see the class comment).
  bool _ourVideoIsBack(AdSample s, AdSample? prev) {
    if (_reason == AdSignal.otherVideo || _reason == AdSignal.otherDuration) {
      final durationKnown = expectedDuration >= _minComparableDuration;
      return s.videoId == videoId && (!durationKnown || s.duration > 0);
    }
    if (s.state == PlayerState.ended || s.state == PlayerState.cued) return true;
    return _clockRuns(s, prev);
  }

  /// PLAYING in both readings, close together, and the clock moved.
  bool _clockRuns(AdSample s, AdSample? prev) =>
      prev != null &&
      s.state == PlayerState.playing &&
      prev.state == PlayerState.playing &&
      s.at - prev.at <= maxGap &&
      (s.time - prev.time).abs() > 0.02;
}

/// One script for a native webview's player page: the same four readings as
/// ytDirectRead (state, time, duration, video id), as a JSON string.
const nativeAdProbe =
    '(function(){try{var d=player.getVideoData()||{};return JSON.stringify({s:player.getPlayerState(),'
    "t:player.getCurrentTime(),d:player.getDuration(),v:d.video_id||''});}catch(e){return '';}})()";

/// Parses the native probe's result ([nativeAdProbe]): a JSON
/// string, which Android's webview returns quoted once more. Null if unreadable.
AdSample? parseNativeAdProbe(Duration at, Object? result) {
  try {
    Object? v = result;
    if (v is String && v.startsWith('"')) v = jsonDecode(v);
    if (v is! String || v.isEmpty) return null;
    final m = jsonDecode(v) as Map<String, dynamic>;
    return AdSample(
      at: at,
      state: PlayerState.fromCode((m['s'] as num?)?.toInt() ?? -2),
      time: (m['t'] as num?)?.toDouble() ?? 0,
      duration: (m['d'] as num?)?.toDouble() ?? 0,
      videoId: m['v'] as String? ?? '',
    );
  } catch (_) {
    return null;
  }
}
