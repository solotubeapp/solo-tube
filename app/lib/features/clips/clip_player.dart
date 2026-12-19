import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../../core/platform/youtube_embed.dart';
import '../../models/clip.dart';
import 'clip_logic.dart';

typedef ClipEventSink = void Function(Clip clip, ClipEvent event, double positionSec);

/// Plays one clip: cued at its start, looped at its end, paused when it is not the
/// visible clip. Subclasses talk to a real player; the rules (loop, engagement events,
/// tap-to-play fallback) live here so they are tested without one.
abstract class ClipPlayback extends ChangeNotifier {
  ClipPlayback(this.clip, {required this.onEvent}) : engagement = ClipEngagement(clip), position = ValueNotifier(clip.startSec);

  final Clip clip;
  final ClipEventSink onEvent;
  final ClipEngagement engagement;

  /// Playback position in video seconds, several updates a second. Widgets that show
  /// it listen here; the playback itself notifies only on coarser changes.
  final ValueNotifier<double> position;

  bool playing = false;

  /// Whether this clip has played at least once (the poster hides then).
  bool started = false;

  /// Play was asked for but the browser blocked it (iOS Safari allows sound only
  /// after a tap in the page): the clip shows a tap-to-play overlay.
  bool needsTap = false;

  /// The player reported an error (video removed, embedding disabled...).
  bool failed = false;

  /// The learner paused it with a tap (the clip does not resume by itself then).
  bool userPaused = false;

  double rate = 1.0;
  bool _wantPlay = false;
  bool _disposed = false;
  Timer? _tapTimer;

  /// How long a play request may take before the tap-to-play overlay shows.
  @visibleForTesting
  static Duration autoplayGrace = const Duration(milliseconds: 2500);

  /// How long YouTube's own centre control (its play/pause disc) may show after a
  /// start, resume or seek. Its title bar, "More videos" row and logo never show:
  /// the player page turns them off (app) or crops them off (web), see
  /// CroppedYoutubePlayerController. The centre one can't be cropped, so on the web
  /// the clip shows its own opaque button over it meanwhile ([youtubeCentreUp]).
  static const centreShow = Duration(milliseconds: 5500);

  /// Whether YouTube's frame is cross-origin, so its UI is cropped, not turned off
  /// (the web). Tests set it.
  static bool web = kIsWeb;

  /// After looping, how long to wait for the player to land at the start before
  /// another loop may be asked for (position ticks from before the seek don't count).
  static const loopRetry = Duration(milliseconds: 2500);

  Timer? _centreTimer, _loopGuard;

  /// Web: YouTube's centre control may be up after a start or seek.
  bool get youtubeCentreUp => web && (_centreTimer?.isActive ?? false);

  // Player hooks --------------------------------------------------------------
  @protected
  Future<void> playerPlay();
  @protected
  Future<void> playerPause();
  @protected
  Future<void> playerSeek(double seconds);
  @protected
  Future<void> playerRate(double r);

  /// The video surface (16:9).
  Widget buildVideo(BuildContext context);

  // Controls ------------------------------------------------------------------

  /// Starts or resumes playback (no-op after the learner paused it, unless [force]).
  Future<void> play({bool force = false}) async {
    if (_disposed || failed || (userPaused && !force)) return;
    if (force) userPaused = false;
    _wantPlay = true;
    _tapTimer?.cancel();
    _tapTimer = Timer(autoplayGrace, () {
      if (_disposed || playing || !_wantPlay || failed) return;
      needsTap = true;
      notifyListeners();
    });
    await playerPlay();
  }

  Future<void> pause() async {
    _wantPlay = false;
    _tapTimer?.cancel();
    if (_disposed) return;
    await playerPause();
  }

  /// A tap on the video: pause, or play (also the answer to the tap-to-play overlay,
  /// which runs inside the tap so the browser counts it as a user gesture).
  Future<void> togglePlay() async {
    if (playing) {
      userPaused = true;
      notifyListeners();
      return pause();
    }
    needsTap = false;
    notifyListeners();
    return play(force: true);
  }

  /// Replay button: back to the start of the clip and play.
  Future<void> replay() async {
    _emit(engagement.onReplay());
    await _seek(clip.startSec);
    await play(force: true);
  }

  /// Plays one line again (word sheet "replay sentence").
  Future<void> replayFrom(double seconds) async {
    await _seek(seconds.clamp(clip.startSec, clip.endSec).toDouble());
    await play(force: true);
  }

  Future<void> setRate(double r) async {
    rate = r;
    notifyListeners();
    if (!_disposed) await playerRate(r);
  }

  /// The learner left this clip for another one.
  void leave() {
    final e = engagement.onLeave();
    if (e != null) _emit(e);
  }

  // Player events -------------------------------------------------------------

  /// Position tick from the player.
  @protected
  void onTick(double t) {
    if (_disposed) return;
    position.value = t;
    for (final e in engagement.onTick(t, playing: playing)) {
      _emit(e);
    }
    if (playing && engagement.reachedEnd(t)) {
      if (!(_loopGuard?.isActive ?? false)) unawaited(_loop());
    } else if (t < clip.endSec - 1) {
      _loopGuard?.cancel(); // the loop landed
    }
  }

  /// Playing / not playing from the player.
  @protected
  void onPlaying(bool p) {
    if (_disposed || p == playing) return;
    playing = p;
    if (p) {
      _markSeek();
      started = true;
      needsTap = false;
      _tapTimer?.cancel();
      if (rate != 1.0) unawaited(playerRate(rate));
    }
    notifyListeners();
  }

  /// The video itself ended (a clip at the very end of a video).
  @protected
  void onEnded() {
    engagement.onTick(clip.endSec, playing: true).forEach(_emit);
    if (_wantPlay) unawaited(_loop());
  }

  @protected
  void onError() {
    if (failed) return;
    failed = true;
    needsTap = false;
    _tapTimer?.cancel();
    notifyListeners();
  }

  bool _looping = false;
  bool _retried = false;

  Future<void> _loop() async {
    if (_looping || _disposed) return;
    _looping = true;
    _loopGuard?.cancel();
    _loopGuard = Timer(loopRetry, () {});
    try {
      await _seek(clip.startSec);
      if (_wantPlay) await playerPlay();
    } finally {
      _looping = false;
    }
  }

  Future<void> _seek(double t) async {
    if (_disposed) return;
    engagement.onSeek();
    position.value = t;
    _markSeek();
    await playerSeek(t);
  }

  void _markSeek() {
    if (_disposed || !web) return;
    _centreTimer?.cancel();
    _centreTimer = Timer(centreShow, notifyListeners);
    notifyListeners();
  }

  void _emit(ClipEvent e) => onEvent(clip, e, position.value - clip.startSec);

  bool get disposed => _disposed;

  /// Whether playback is wanted (asked for and not paused since).
  @protected
  bool get wantsPlay => _wantPlay;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  @mustCallSuper
  void dispose() {
    _disposed = true;
    _tapTimer?.cancel();
    _centreTimer?.cancel();
    _loopGuard?.cancel();
    position.dispose();
    super.dispose();
  }
}

/// A clip played through the embedded YouTube player (16:9, our own subtitles; the
/// player's controls, captions and title overlays stay hidden). Seeks, caption hiding
/// and input locking go through [YoutubeEmbed], which makes them work on the web too.
class YoutubeClipPlayback extends ClipPlayback {
  YoutubeClipPlayback(super.clip, {required super.onEvent, double rate = 1.0, YoutubeEmbed? embed})
    : embed = embed ?? IframeYoutubeEmbed(key: 'clip-${clip.id}') {
    this.rate = rate;
    _valueSub = this.embed.values.listen(_onValue);
    _posSub = this.embed.positions.listen(onTick);
    _reloadSub = this.embed.reloads.listen((_) => unawaited(_recover()));
    // Cued once at the clip start: the first frame is ready when it becomes current,
    // and play starts right there.
    unawaited(this.embed.cue(clip.videoId, startSeconds: clip.startSec));
  }

  final YoutubeEmbed embed;
  StreamSubscription<YoutubePlayerValue>? _valueSub;
  StreamSubscription<double>? _posSub;
  StreamSubscription<void>? _reloadSub;
  PlayerState _state = PlayerState.unknown;

  // The player's page loaded again, empty (its view was rebuilt elsewhere): cue the
  // clip where it was and play on if it was playing (QA round 6 iPhone H1).
  Future<void> _recover() async {
    if (disposed) return;
    final at = position.value.clamp(clip.startSec, clip.endSec).toDouble();
    final resume = wantsPlay && !userPaused;
    _state = PlayerState.unknown;
    onPlaying(false);
    await embed.cue(clip.videoId, startSeconds: at);
    if (resume && !disposed) await play();
  }

  void _onValue(YoutubePlayerValue v) {
    // YouTube's frame starts empty (the clip is cued into it), and on the web that
    // empty embed reports "invalid parameter" a moment after it is ready, while the
    // cued clip goes on to play. Our video ids come from the catalogue, so only the
    // errors about the video itself (removed, private, not embeddable...) fail it.
    if (v.error != YoutubeError.none && v.error != YoutubeError.invalidParam) {
      // A streaming error (5) in a clip that was already playing is usually
      // transient: cue it again where it was, once, before showing it as failed.
      if (v.error == YoutubeError.html5Error && started && !_retried && !failed) {
        _retried = true;
        unawaited(Future<void>(_recover)); // not from inside the player's event
      } else {
        onError();
      }
    }
    if (v.playerState == _state) return;
    _state = v.playerState;
    // Our bilingual lines replace YouTube's captions.
    if (_state == PlayerState.playing) embed.hideCaptions();
    if (_state == PlayerState.ended) onEnded();
    onPlaying(_state == PlayerState.playing);
  }

  @override
  Future<void> playerPlay() => embed.play();

  @override
  Future<void> playerPause() => embed.pause();

  @override
  Future<void> playerSeek(double seconds) => embed.seekTo(seconds);

  @override
  Future<void> playerRate(double r) => embed.setRate(r);

  @override
  Widget buildVideo(BuildContext context) => embed.view();

  @override
  void dispose() {
    _valueSub?.cancel();
    _posSub?.cancel();
    _reloadSub?.cancel();
    unawaited(embed.close());
    super.dispose();
  }
}

/// Creates the playback of a clip. Tests override it with a fake player.
typedef ClipPlaybackFactory = ClipPlayback Function(Clip clip, {required ClipEventSink onEvent, required double rate});

final clipPlaybackFactoryProvider = Provider<ClipPlaybackFactory>(
  (ref) =>
      (clip, {required onEvent, required rate}) => YoutubeClipPlayback(clip, onEvent: onEvent, rate: rate),
);
