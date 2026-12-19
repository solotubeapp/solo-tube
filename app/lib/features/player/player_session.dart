import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../../core/events.dart';
import '../../core/platform/browser_fullscreen.dart';
import '../../core/platform/yt_direct.dart';
import '../../data/repository.dart';
import '../../models/models.dart';
import 'transcript.dart' show TranscriptSource;

/// Index of the cue playing at [t] (binary search), or -1 before the first cue.
/// Between two cues the previous one stays current so the subtitle band does not
/// flicker during short pauses.
int cueIndexAt(List<Cue> cues, double t) {
  if (cues.isEmpty || t < cues.first.start) return -1;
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

/// Learning-mode playback rules on top of the YouTube player: loop one sentence,
/// pause after each sentence, previous/next sentence, resume after a word lookup.
/// Pure logic, unit-tested without a player.
class SentenceRules {
  bool loop = false;
  bool autoPause = false;
  int _lastIndex = -1;
  int? _pausedAt; // cue index we auto-paused after; playing again continues

  /// Returns the action to take for a new position.
  RuleAction onPosition(List<Cue> cues, double t, {required bool playing}) {
    final i = cueIndexAt(cues, t);
    if (!playing || i < 0) {
      _lastIndex = i;
      return const RuleAction.none();
    }
    final cue = cues[i];
    // Loop: when the current sentence ends (or the next one starts), jump back.
    if (loop && _lastIndex >= 0 && _lastIndex < cues.length) {
      final looping = cues[_lastIndex];
      if (t >= looping.end - 0.05 || i > _lastIndex) {
        return RuleAction.seek(looping.start);
      }
    }
    // Auto-pause: once per sentence, at its end.
    if (autoPause && t >= cue.end - 0.08 && _pausedAt != i) {
      _pausedAt = i;
      _lastIndex = i;
      return const RuleAction.pause();
    }
    if (autoPause && i > _lastIndex && _lastIndex >= 0 && _pausedAt != _lastIndex) {
      // Skipped past the end between two ticks (long cue gap): pause at the boundary.
      _pausedAt = _lastIndex;
      final prev = _lastIndex;
      _lastIndex = i;
      return RuleAction.pauseAndSeek(cues[prev].end - 0.05);
    }
    _lastIndex = i;
    return const RuleAction.none();
  }

  void resetAfterSeek() {
    _lastIndex = -1;
    _pausedAt = null;
  }

  /// Marks the loop anchor explicitly (when the user enables loop or jumps).
  void anchor(int i) => _lastIndex = i;
}

class RuleAction {
  const RuleAction.none() : kind = 0, to = 0;
  const RuleAction.pause() : kind = 1, to = 0;
  const RuleAction.seek(this.to) : kind = 2;
  const RuleAction.pauseAndSeek(this.to) : kind = 3;
  final int kind;
  final double to;

  bool get isNone => kind == 0;
  bool get pauses => kind == 1 || kind == 3;
  bool get seeks => kind == 2 || kind == 3;
}

/// The browser's side of the player's web fullscreen (a fake in tests).
class WebFullscreen {
  const WebFullscreen();

  /// Whether the browser has a real fullscreen (not iPhone browsers).
  bool get supported => browserFullscreenSupported();

  /// The browser's real fullscreen where it has one (not iPhone browsers).
  void request() => requestBrowserFullscreen();
  void exit() => exitBrowserFullscreen();

  /// Calls [onExit] when the browser leaves fullscreen by itself; returns the
  /// function that stops listening.
  void Function() listenForExit(void Function() onExit) => onBrowserFullscreenExit(onExit);
}

/// State of one watch session, shared by the portrait and fullscreen layouts.
class PlayerSession extends ChangeNotifier implements TranscriptSource {
  PlayerSession({
    required this.videoId,
    required this.repo,
    required this.events,
    required this.nativeLang,
    double startAt = 0,
    double rate = 1.0,
    WebFullscreen? webFullscreen,
  })
    // ignore: prefer_initializing_formals
    : _rate = rate,
       _web = webFullscreen ?? (kIsWeb ? const WebFullscreen() : null) {
    controller = YoutubePlayerController(
      params: const YoutubePlayerParams(
        showControls: false,
        showFullscreenButton: false,
        enableCaption: false,
        showVideoAnnotations: false,
        strictRelatedVideos: true,
        playsInline: true,
        enableKeyboard: false,
        pointerEvents: PointerEvents.none, // our own gesture layer sits on top
        interfaceLanguage: 'en',
      ),
      key: videoId,
    );
    _resumeAt = startAt;
    _sub = controller.videoStateStream.listen(_onVideoState);
    _valueSub = controller.stream.listen(_onValue);
    // The video is cued once, in _load, when the resume point is known: a second
    // cue issued before the player is ready can be lost and restart at 0:00.
    // Progress is saved every 30 s while playing, on pause and on close: at scale a
    // timer that also fires while paused would be pure database write load.
    _saveTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (playing) saveProgress();
    });
    _load();
  }

  final String videoId;
  final SoloRepository repo;
  final EventLogger events;
  final String nativeLang;
  late final YoutubePlayerController controller;

  final rules = SentenceRules();
  StreamSubscription<YoutubeVideoState>? _sub;
  StreamSubscription<YoutubePlayerValue>? _valueSub;
  Timer? _saveTimer;

  VideoDetail? detail;
  @override
  List<Cue> cues = const [];
  Object? loadError;
  bool subtitlesMissing = false;

  /// Playback position, updated several times a second. Widgets that show it listen
  /// to [positionListenable]; the session itself only notifies on coarser changes
  /// (cue, play state, errors), so the screen doesn't rebuild on every tick.
  final positionListenable = ValueNotifier<double>(0);
  double get position => positionListenable.value;
  set position(double v) => positionListenable.value = v;
  double duration = 0;
  bool _durationAsked = false;
  bool _disposed = false;
  double _watched = 0; // seconds actually watched, for watched_delta_sec
  double _watchedSent = 0;
  double _lastTick = -1;
  double _savedAt = -1;
  @override
  int index = -1;
  bool playing = false;
  bool ended = false;
  bool _startLogged = false;
  bool _endLogged = false;
  double _rate;
  double _resumeAt = 0;
  YoutubeError? playerError;

  double get rate => _rate;
  Cue? get cue => index >= 0 && index < cues.length ? cues[index] : null;

  Future<void> _load() async {
    try {
      final results = await Future.wait([
        repo.video(videoId),
        repo.subtitles(videoId, nativeLang).catchError((Object e) {
          if (e is NotFoundException) {
            subtitlesMissing = true;
            return <Cue>[];
          }
          throw e;
        }),
      ]);
      if (_disposed) return;
      detail = results[0] as VideoDetail;
      cues = results[1] as List<Cue>;
      if (duration == 0) duration = detail!.card.durationSec.toDouble();
      // Resume where the user left off (a couple of seconds early, for context).
      if (_resumeAt == 0 && detail!.card.positionSec > 5 && !detail!.card.completed) {
        _resumeAt = (detail!.card.positionSec - 2).clamp(0, double.infinity).toDouble();
      }
    } catch (e) {
      if (_disposed) return;
      loadError = e;
    }
    if (!_cued) {
      _cued = true;
      if (_resumeAt > 0 && position == 0) position = _resumeAt; // show where it resumes, not 0:00
      unawaited(controller.cueVideoById(videoId: videoId, startSeconds: _resumeAt > 0 ? _resumeAt : null));
    }
    notifyListeners();
  }

  bool _cued = false;

  Future<void> retry() async {
    loadError = null;
    notifyListeners();
    await _load();
  }

  /// YouTube's own player state (cued, buffering, playing, paused, ended...).
  PlayerState playerState = PlayerState.unknown;

  /// Whether playback has started at least once in this session.
  bool started = false;

  void _onValue(YoutubePlayerValue v) {
    final nowPlaying = v.playerState == PlayerState.playing;
    if (v.playerState != playerState) {
      // YouTube shows its title bar for a few seconds whenever playback starts or
      // resumes; on the very first start some videos also show a "paid promotion"
      // label in the top-left for up to ~10 s. Mask both (see recentlySeeked).
      if (nowPlaying) _markSeek(firstStart: !started);
      playerState = v.playerState;
      if (nowPlaying) started = true;
      if (kIsWeb) ytLockInput(videoId);
      notifyListeners();
    }
    if (v.error != YoutubeError.none && v.error != playerError) {
      playerError = v.error;
      notifyListeners();
    }
    if (v.playerState == PlayerState.ended && !ended) {
      ended = true;
      _logEnd();
      saveProgress();
    }
    if (nowPlaying != playing) {
      playing = nowPlaying;
      if (!playing) unawaited(saveProgress());
      if (playing) {
        ended = false;
        _hideYoutubeCaptions();
        if (_rate != 1.0) controller.setPlaybackRate(_rate);
        if (!_startLogged) {
          _startLogged = true;
          events.log('video_start', videoId: videoId, positionSec: position);
        }
      }
      notifyListeners();
    }
  }

  /// Our own bilingual subtitles replace YouTube's: some videos turn the creator's
  /// captions on by default despite cc_load_policy=0, so the captions module is
  /// unloaded whenever playback starts.
  /// YouTube loads the module shortly after playback starts, so this runs at start,
  /// again a moment later, and then at most every 10 s on sentence changes.
  void _hideYoutubeCaptions() {
    _lastCcHide = DateTime.now();
    void run() {
      if (_disposed) return;
      if (kIsWeb) {
        ytDirectCall(videoId, 'unloadModule', ['captions']);
        ytDirectCall(videoId, 'unloadModule', ['cc']);
      } else {
        controller.webViewController.runJavaScript('try{player.unloadModule("captions");player.unloadModule("cc");}catch(e){}').catchError((Object _) {});
      }
    }

    run();
    Timer(const Duration(milliseconds: 1500), run);
    Timer(const Duration(seconds: 4), run);
  }

  DateTime _lastCcHide = DateTime(2000);

  void _onVideoState(YoutubeVideoState s) {
    final t = s.position.inMilliseconds / 1000;
    if (playing && _lastTick >= 0) {
      final dt = t - _lastTick;
      if (dt > 0 && dt < 2) _watched += dt; // ignore seeks
    }
    _lastTick = t;
    position = t;
    if (duration == 0 && !_durationAsked) {
      _durationAsked = true;
      controller.duration.then((d) {
        if (d > 0) {
          duration = d;
        } else {
          _durationAsked = false; // not known yet; ask again on a later tick
        }
      }).ignore();
    }
    final action = rules.onPosition(cues, t, playing: playing);
    if (!action.isNone) {
      if (action.pauses) controller.pauseVideo();
      if (action.seeks) _seek(action.to);
    }
    final i = cueIndexAt(cues, t);
    if (duration > 0 && t >= duration * 0.9) _logEnd();
    if (i != index) {
      index = i;
      if (playing && DateTime.now().difference(_lastCcHide) > const Duration(seconds: 10)) _hideYoutubeCaptions();
      notifyListeners();
    }
  }

  void _logEnd() {
    if (_endLogged) return;
    _endLogged = true;
    events.log('video_end', videoId: videoId, positionSec: position);
  }

  // Controls -----------------------------------------------------------------

  Future<void> togglePlay() async {
    if (playing) {
      await controller.pauseVideo();
    } else {
      if (ended) await _seek(0);
      await controller.playVideo();
    }
  }

  Future<void> seekTo(double t) async {
    final to = t.clamp(0, duration > 0 ? duration - 0.5 : t).toDouble();
    rules.resetAfterSeek();
    position = to;
    index = cueIndexAt(cues, to);
    rules.anchor(index);
    notifyListeners();
    await _seek(to);
  }

  Future<void> seekBy(double delta) => seekTo(position + delta);

  /// Seeks the YouTube player. On web the plugin's bridge drops two-argument calls
  /// (see ytDirectCall), so the player is called directly there.
  Future<void> _seek(double t) async {
    _markSeek();
    if (kIsWeb && ytDirectCall(videoId, 'seekTo', [t, true])) return;
    await controller.seekTo(seconds: t, allowSeekAhead: true);
  }

  /// YouTube shows its title bar, logo and a "More videos" card for a few seconds
  /// after every seek, even with controls off; the player masks those strips while
  /// [recentlySeeked] is true.
  bool get recentlySeeked => _seekMaskTimer?.isActive ?? false;
  Timer? _seekMaskTimer;

  /// True for the first ~10 s of the first playback: the top strip stays masked
  /// (YouTube's "includes paid promotion" label sits there).
  bool get firstStartTop => _firstStartTimer?.isActive ?? false;
  Timer? _firstStartTimer;

  void _markSeek({bool firstStart = false}) {
    _seekMaskTimer?.cancel();
    _seekMaskTimer = Timer(const Duration(milliseconds: 3500), () => notifyListeners());
    if (firstStart) {
      _firstStartTimer?.cancel();
      _firstStartTimer = Timer(const Duration(seconds: 11), () => notifyListeners());
    }
    notifyListeners();
  }

  /// Web only: the iframe player has no fullscreen of its own there, so the player
  /// screen lays the video out full-screen itself and asks the browser for real
  /// fullscreen where the Fullscreen API exists (not on iPhone).
  bool pseudoFullscreen = false;

  /// The web fullscreen; null in the native apps (the player's own fullscreen).
  final WebFullscreen? _web;
  void Function()? _stopExitListener;

  void enterFullscreen() {
    final web = _web;
    if (web == null) {
      controller.enterFullScreen();
      return;
    }
    if (pseudoFullscreen || _disposed) return;
    pseudoFullscreen = true;
    web.request();
    // The browser can leave fullscreen without the app (Android Chrome's Back, Esc):
    // the layout follows, or a portrait "fullscreen" would stay on screen (QA round
    // 5 Android M3).
    _stopExitListener = web.listenForExit(_onBrowserExit);
    notifyListeners();
  }

  void exitFullscreen() {
    final web = _web;
    if (web == null) {
      controller.exitFullScreen();
      return;
    }
    if (!pseudoFullscreen || _disposed) return;
    _leaveWebFullscreen();
    web.exit();
  }

  void _onBrowserExit() {
    if (!pseudoFullscreen || _disposed) return;
    _leaveWebFullscreen();
  }

  void _leaveWebFullscreen() {
    _stopExitListener?.call();
    _stopExitListener = null;
    pseudoFullscreen = false;
    notifyListeners();
  }

  Future<void> previousSentence() async {
    if (cues.isEmpty) return seekBy(-5);
    // Restart the current sentence if we are more than 1.5 s into it.
    final i = index < 0 ? 0 : index;
    final target = (position - cues[i].start > 1.5 || i == 0) ? i : i - 1;
    await seekTo(cues[target].start);
    if (!playing) await controller.playVideo();
  }

  Future<void> nextSentence() async {
    if (cues.isEmpty) return seekBy(5);
    final i = index + 1;
    if (i >= cues.length) return;
    await seekTo(cues[i].start);
    if (!playing) await controller.playVideo();
  }

  @override
  Future<void> replaySentence(int i) async {
    if (i < 0 || i >= cues.length) return;
    await seekTo(cues[i].start);
    await controller.playVideo();
  }

  Future<void> setRate(double r) async {
    _rate = r;
    notifyListeners();
    await controller.setPlaybackRate(r);
  }

  void setLoop(bool v) {
    rules.loop = v;
    rules.anchor(index);
    notifyListeners();
  }

  void setAutoPause(bool v) {
    rules.autoPause = v;
    notifyListeners();
  }

  bool _wasPlaying = false;

  /// Pause for a word lookup; [endLookup] resumes only if the video was playing.
  Future<void> beginLookup() async {
    _wasPlaying = playing;
    if (playing) await controller.pauseVideo();
  }

  Future<void> endLookup() async {
    if (!_wasPlaying) return;
    _wasPlaying = false;
    await _seek((position - 1).clamp(0, double.infinity).toDouble());
    await controller.playVideo();
  }

  Future<void> saveProgress() async {
    if (position < 3 || (position - _savedAt).abs() < 1) return;
    final dur = duration > 0 ? duration.round() : (detail?.card.durationSec ?? 0);
    final delta = (_watched - _watchedSent).clamp(0.0, 600.0).toDouble();
    final at = position;
    try {
      await repo.saveProgress(videoId, at, dur, watchedDelta: delta);
      _savedAt = at;
      _watchedSent += delta;
    } catch (_) {}
  }

  @override
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _seekMaskTimer?.cancel();
    _firstStartTimer?.cancel();
    _stopExitListener?.call();
    if (pseudoFullscreen) _web?.exit();
    _saveTimer?.cancel();
    unawaited(saveProgress());
    _sub?.cancel();
    _valueSub?.cancel();
    unawaited(controller.close());
    positionListenable.dispose();
    super.dispose();
  }
}
