import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../../models/clip.dart';
import '../../theme/colors.dart';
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
    if (playing && engagement.reachedEnd(t)) unawaited(_loop());
  }

  /// Playing / not playing from the player.
  @protected
  void onPlaying(bool p) {
    if (_disposed || p == playing) return;
    playing = p;
    if (p) {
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

  Future<void> _loop() async {
    if (_looping) return;
    _looping = true;
    try {
      await _seek(clip.startSec);
      if (_wantPlay) await playerPlay();
    } finally {
      _looping = false;
    }
  }

  Future<void> _seek(double t) async {
    engagement.onSeek();
    position.value = t;
    if (!_disposed) await playerSeek(t);
  }

  void _emit(ClipEvent e) => onEvent(clip, e, position.value - clip.startSec);

  bool get disposed => _disposed;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  @mustCallSuper
  void dispose() {
    _disposed = true;
    _tapTimer?.cancel();
    position.dispose();
    super.dispose();
  }
}

/// A clip played through the embedded YouTube player (16:9, our own subtitles; the
/// player's controls, captions and title overlays stay hidden).
class YoutubeClipPlayback extends ClipPlayback {
  YoutubeClipPlayback(super.clip, {required super.onEvent, double rate = 1.0}) {
    this.rate = rate;
    controller = YoutubePlayerController(
      params: const YoutubePlayerParams(
        showControls: false,
        showFullscreenButton: false,
        enableCaption: false,
        showVideoAnnotations: false,
        strictRelatedVideos: true,
        playsInline: true,
        enableKeyboard: false,
        pointerEvents: PointerEvents.none, // our gesture layer sits on top
        interfaceLanguage: 'en',
      ),
      key: 'clip-${clip.id}',
    );
    _valueSub = controller.stream.listen(_onValue);
    _stateSub = controller.videoStateStream.listen((s) => onTick(s.position.inMilliseconds / 1000));
    // Cued once at the clip start: the first frame is ready when it becomes current,
    // and play starts right there.
    unawaited(controller.cueVideoById(videoId: clip.videoId, startSeconds: clip.startSec));
  }

  late final YoutubePlayerController controller;
  StreamSubscription<YoutubePlayerValue>? _valueSub;
  StreamSubscription<YoutubeVideoState>? _stateSub;
  PlayerState _state = PlayerState.unknown;

  void _onValue(YoutubePlayerValue v) {
    if (v.error != YoutubeError.none) onError();
    if (v.playerState == _state) return;
    _state = v.playerState;
    if (_state == PlayerState.playing) _hideYoutubeCaptions();
    if (_state == PlayerState.ended) onEnded();
    onPlaying(_state == PlayerState.playing);
  }

  /// Our bilingual lines replace YouTube's captions: some videos turn the creator's
  /// captions on despite cc_load_policy=0, so the module is unloaded when playback
  /// starts (and again shortly after, when YouTube loads it late).
  void _hideYoutubeCaptions() {
    void run() {
      if (disposed) return;
      controller.webViewController.runJavaScript('try{player.unloadModule("captions");player.unloadModule("cc");}catch(e){}').catchError((Object _) {});
    }

    run();
    Timer(const Duration(milliseconds: 1500), run);
  }

  @override
  Future<void> playerPlay() => controller.playVideo();

  @override
  Future<void> playerPause() => controller.pauseVideo();

  @override
  Future<void> playerSeek(double seconds) => controller.seekTo(seconds: seconds, allowSeekAhead: true);

  @override
  Future<void> playerRate(double r) => controller.setPlaybackRate(r);

  @override
  Widget buildVideo(BuildContext context) =>
      YoutubePlayer(controller: controller, aspectRatio: 16 / 9, backgroundColor: StColors.black, enableFullScreenOnVerticalDrag: false);

  @override
  void dispose() {
    _valueSub?.cancel();
    _stateSub?.cancel();
    unawaited(controller.close());
    super.dispose();
  }
}

/// Creates the playback of a clip. Tests override it with a fake player.
typedef ClipPlaybackFactory = ClipPlayback Function(Clip clip, {required ClipEventSink onEvent, required double rate});

final clipPlaybackFactoryProvider = Provider<ClipPlaybackFactory>(
  (ref) =>
      (clip, {required onEvent, required rate}) => YoutubeClipPlayback(clip, onEvent: onEvent, rate: rate),
);
