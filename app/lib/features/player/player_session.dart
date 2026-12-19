import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener, AppLifecycleState;
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../../core/events.dart';
import '../../core/platform/browser_fullscreen.dart';
import '../../core/platform/yt_direct.dart';
import '../../data/repository.dart';
import '../../models/models.dart';
import 'transcript.dart' show TranscriptSource;
import 'ad_detector.dart';
import 'cropped_player.dart';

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
///
/// With both on, Loop wins: the sentence jumps back with a seek and never pauses,
/// because a paused YouTube player shows its own UI, which the player then has to
/// mask for the whole pause.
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
    // Auto-pause: once per sentence, at its end (Loop, when on, has jumped back).
    if (autoPause && !loop && t >= cue.end - 0.08 && _pausedAt != i) {
      _pausedAt = i;
      _lastIndex = i;
      return const RuleAction.pause();
    }
    if (autoPause && !loop && i > _lastIndex && _lastIndex >= 0 && _pausedAt != _lastIndex) {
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
    controller = CroppedYoutubePlayerController(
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
      if (playing && !ads.suspect) saveProgress();
    });
    // Reads the player a few times a second for the ad detector. On the web the
    // read is a direct, synchronous call into the player's frame; natively it is one
    // script in the webview.
    _clock.start();
    _startAdProbe();
    // In the background (natively each reading is a script in the webview) the
    // readings stop, and start again when the app is back (QA round 7 Android L8).
    _lifecycle = AppLifecycleListener(onStateChange: _onLifecycle);
    _load();
  }

  late final AppLifecycleListener _lifecycle;

  void _onLifecycle(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _startAdProbe();
    } else if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) {
      _adTimer?.cancel();
      _adTimer = null;
    }
  }

  void _startAdProbe() {
    if (_disposed || (_adTimer?.isActive ?? false)) return;
    _adTimer = Timer.periodic(adProbeInterval, (_) => _probeTick());
  }

  /// How often the player is read for the ad detector.
  static Duration get adProbeInterval => Duration(milliseconds: kIsWeb ? 250 : 500);

  /// Whether the player is being read for the ad detector (not in the background).
  @visibleForTesting
  bool get adProbeRunning => _adTimer?.isActive ?? false;

  /// A timer tick: a player at rest (paused, cued, ended, not loaded yet) is not
  /// read unless an ad is suspected; an ad starts with a state change, which reads
  /// the player at once (see _onValue).
  void _probeTick() {
    if (!ads.suspect && playerResting) return;
    _probeAd();
  }

  /// Whether YouTube's player is at rest: nothing plays, so no ad can start
  /// without a state change first.
  @visibleForTesting
  bool get playerResting => switch (playerState) {
    PlayerState.paused || PlayerState.cued || PlayerState.ended || PlayerState.unknown || PlayerState.unStarted => true,
    _ => false,
  };

  final String videoId;
  final SoloRepository repo;
  final EventLogger events;
  final String nativeLang;
  late final YoutubePlayerController controller;

  final rules = SentenceRules();

  /// Tells when YouTube plays an ad in place of [videoId] (see [adShowing]).
  late final AdDetector ads = AdDetector(videoId: videoId);
  final _clock = Stopwatch();
  Timer? _adTimer;
  bool _probing = false;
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
      // The catalog's duration is our video's; one read from the player may have
      // been an ad's.
      final catalogDuration = detail!.card.durationSec.toDouble();
      if (catalogDuration > 0) duration = catalogDuration;
      ads.expectedDuration = catalogDuration;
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
      unawaited(_cue());
    }
    notifyListeners();
  }

  bool _cued = false;

  /// The player's page never became ready (slow or failed network, a webview
  /// that hung): the screen offers to load it again ([reloadPlayer]).
  bool playerStuck = false;

  // The plugin gives up on a player that is not ready within 30 s. The first
  // time, the player's page is loaded again; after that the screen says so.
  Future<void> _cue({bool reloaded = false}) async {
    _noteOwnSeek(); // the clock starts again at the resume point
    try {
      await controller.cueVideoById(videoId: videoId, startSeconds: _resumeAt > 0 ? _resumeAt : null);
    } on TimeoutException {
      if (_disposed) return;
      if (!reloaded && !kIsWeb) {
        await controller.webViewController.reload().catchError((Object _) {});
        return _cue(reloaded: true);
      }
      playerStuck = true;
      notifyListeners();
    } catch (_) {
      // A closed controller (the screen left while loading): nothing to show.
    }
  }

  Future<void> reloadPlayer() async {
    playerStuck = false;
    notifyListeners();
    if (!kIsWeb) await controller.webViewController.reload().catchError((Object _) {});
    await _cue(reloaded: true);
  }

  Future<void> retry() async {
    loadError = null;
    notifyListeners();
    await _load();
  }

  /// YouTube's own player state (cued, buffering, playing, paused, ended...).
  PlayerState playerState = PlayerState.unknown;

  /// Whether playback has started at least once in this session.
  bool started = false;

  /// Whether YouTube's loading cover (the plugin's: the thumbnail on a plain
  /// background, which takes taps) is over the player: the video is not cued yet,
  /// or YouTube is (re)loading it. Our controls under it can be neither seen nor
  /// tapped, so the screen draws its own loading sign, Back and messages above it.
  bool get playerLoading => playerState == PlayerState.unknown || playerState == PlayerState.unStarted;

  void _onValue(YoutubePlayerValue v) {
    final nowPlaying = v.playerState == PlayerState.playing;
    if (v.playerState != playerState) {
      _probeAd(); // an ad starts and ends with a state change: read the player now
      _stallGrace?.cancel();
      if (v.playerState == PlayerState.buffering) {
        _stallGrace = Timer(stallAfter, () {
          if (!_disposed) notifyListeners();
        });
      }
      // An ad's start is not ours: that is marked when the ad ends (_onAdChanged).
      if (nowPlaying && !ads.suspect) {
        started = true;
        _markYoutubeCentre();
      }
      playerState = v.playerState;
      if (kIsWeb && !adShowing) ytLockInput(videoId);
      notifyListeners();
    }
    if (v.error != YoutubeError.none && v.error != playerError) {
      playerError = v.error;
      notifyListeners();
    }
    if (ads.suspect) {
      // An ad's play/pause/end is not our video's: no progress, speed or events.
      if (nowPlaying != playing) {
        playing = nowPlaying;
        notifyListeners();
      }
      return;
    }
    if (v.playerState == PlayerState.ended && !ended) {
      ended = true;
      _logEnd();
      saveProgress();
    }
    if (nowPlaying != playing) {
      playing = nowPlaying;
      if (!playing) unawaited(saveProgress());
      if (playing) _ourPlaybackStarted();
      notifyListeners();
    }
  }

  /// Our video (not an ad) starts or resumes playing.
  void _ourPlaybackStarted() {
    ended = false;
    _hideYoutubeCaptions();
    if (_rate != 1.0) controller.setPlaybackRate(_rate);
    if (!_startLogged) {
      _startLogged = true;
      events.log('video_start', videoId: videoId, positionSec: position);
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
    // On the web the player is read at once (a synchronous call): an ad that has
    // just started is suspected before its clock reaches the screen.
    if (kIsWeb) _probeAd();
    if (ads.suspect || _unexplainedJump(t)) {
      // The clock may be the ad's: subtitles, progress and the sentence rules wait.
      _lastTick = -1;
      return;
    }
    if (playing && _lastTick >= 0) {
      final dt = t - _lastTick;
      if (dt > 0 && dt < 2) _watched += dt; // ignore seeks
    }
    _lastTick = t;
    position = t;
    if (duration == 0 && !_durationAsked && !ads.suspect) {
      _durationAsked = true;
      controller.duration.then((d) {
        if (d > 0 && !ads.suspect) {
          duration = d;
        } else {
          _durationAsked = false; // not known yet; ask again on a later tick
        }
      }).ignore();
    }
    final action = rules.onPosition(cues, t, playing: playing);
    if (!action.isNone) {
      if (action.pauses) controller.pauseVideo();
      if (action.seeks) _seek(action.to, loop: !action.pauses);
    }
    final i = cueIndexAt(cues, t);
    if (duration > 0 && t >= duration * 0.9) _logEnd();
    if (i != index) {
      index = i;
      if (playing && DateTime.now().difference(_lastCcHide) > const Duration(seconds: 10)) _hideYoutubeCaptions();
      notifyListeners();
    }
  }

  /// A jump back that none of our seeks explains: a mid-roll ad starting at 0:00
  /// before the detector has caught it (natively it reads the player twice a
  /// second). The time shown, the subtitles and the sentence rules keep our
  /// video's position until the detector decides, or for [jumpHold] if it never
  /// does: then the jump is taken as real (QA round 7 iPhone L1: "0:00" during an
  /// ad).
  bool _unexplainedJump(double t) {
    // Before the first play the clock may read 0:00 under the resume point we show.
    if (!started || (_ownSeek?.isActive ?? false) || t >= position - jumpTolerance) {
      _jumpHold?.cancel();
      _jumpHold = null;
      return false;
    }
    final hold = _jumpHold;
    if (hold == null) {
      _jumpHold = Timer(jumpHold, () {});
      return true;
    }
    if (hold.isActive) return true;
    _jumpHold = null;
    return false;
  }

  /// Runs for [AdDetector.seekGrace] after each of our own seeks (and cues).
  Timer? _ownSeek;
  Timer? _jumpHold;

  void _noteOwnSeek() {
    _ownSeek?.cancel();
    _ownSeek = Timer(AdDetector.seekGrace, () {});
  }

  /// A backward step in the player's clock smaller than this is not a jump.
  static const jumpTolerance = 2.0;

  /// How long an unexplained jump back is held before it is believed.
  static const jumpHold = Duration(milliseconds: 1500);

  void _logEnd() {
    if (_endLogged) return;
    _endLogged = true;
    events.log('video_end', videoId: videoId, positionSec: position);
  }

  // Controls -----------------------------------------------------------------

  Future<void> togglePlay() async {
    if (playingOrBuffering) {
      await controller.pauseVideo();
    } else {
      if (ended) await _seek(0);
      await controller.playVideo();
    }
  }

  Future<void> seekTo(double t) async {
    if (adShowing) return; // the player's timeline is the ad's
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
  Future<void> _seek(double t, {bool loop = false}) async {
    _markYoutubeCentre(loop: loop);
    _noteOwnSeek();
    ads.noteSeek(_clock.elapsed);
    if (kIsWeb && ytDirectCall(videoId, 'seekTo', [t, true])) return;
    await controller.seekTo(seconds: t, allowSeekAhead: true);
  }

  /// Web only: whether YouTube's own centre control (a 56 px play/pause disc, or its
  /// buffering ring) may be showing. It sits in the middle of the video, where the
  /// crop (see CroppedYoutubePlayerController) cannot take it away: YouTube shows it
  /// for a few seconds after every start, resume or seek, and while buffering. The
  /// player then shows its own, larger and opaque, play/pause button in the same
  /// place. In the app YouTube's UI is turned off, so this is always false there.
  bool get youtubeCentreUp =>
      web && !adShowing && (playerState == PlayerState.buffering || (_centreTimer?.isActive ?? false));
  Timer? _centreTimer;

  /// Whether YouTube's frame is cross-origin, so its UI is cropped, not turned off
  /// (the web). Tests set it.
  @visibleForTesting
  static bool web = kIsWeb;

  /// How long YouTube's centre control may show after a start, resume or seek.
  /// Measured: up for 3-5 s; a margin on top.
  static const centreShow = Duration(milliseconds: 5500);

  /// The longest the cover stays up without a break while only the sentence loop
  /// keeps seeking (QA round 8 iPhone L1: a 2-4 s sentence looped re-armed it
  /// before it ran out, so the middle of the picture stayed behind a black disc
  /// for the whole loop). After that the loop's seeks stop re-arming it until it
  /// has gone down once; the learner's own actions always re-arm it.
  static const loopCoverLimit = Duration(seconds: 8);

  Timer? _centreChain; // runs for loopCoverLimit from the start of an unbroken cover

  /// [loop]: the seek is the sentence loop's own jump back, not the learner's.
  void _markYoutubeCentre({bool loop = false}) {
    if (!web) return;
    final up = _centreTimer?.isActive ?? false;
    if (!up) {
      _centreChain?.cancel();
      _centreChain = Timer(loopCoverLimit, () {});
    }
    if (loop && up && !(_centreChain?.isActive ?? false)) return;
    _centreTimer?.cancel();
    _centreTimer = Timer(centreShow, () {
      if (!_disposed) notifyListeners();
    });
  }

  /// Web: whether the middle of the picture needs our opaque play/pause over it:
  /// YouTube's centre control may be up after a start or seek ([youtubeCentreUp]),
  /// and it is up while the video is paused or not started (its play button). The
  /// player draws its play/pause there, whatever the layout (QA round 8 iPhone M1:
  /// a sideways phone had it in the bottom bar and nothing over the middle).
  bool get centreCovered => web && !adShowing && (youtubeCentreUp || !playingOrBuffering);

  /// YouTube is buffering our video (a seek, a loop jump, a slow network): the
  /// play/pause cover shows a loading ring rather than "Play" (QA round 8 iPad M1,
  /// iPhone L2). A short buffer (every seek has one) keeps the Pause icon, so a loop
  /// jump never flickers Pause, Play, Pause.
  bool get stalled => !adShowing && playerState == PlayerState.buffering && !(_stallGrace?.isActive ?? false);
  Timer? _stallGrace;

  /// How long a buffer lasts before the cover shows the loading ring.
  static const stallAfter = Duration(milliseconds: 600);

  /// Playback is wanted: playing, or buffering on the way to playing. The cover
  /// shows Pause (or the loading ring), and a tap on it pauses.
  bool get playingOrBuffering => playing || (!adShowing && playerState == PlayerState.buffering);

  // Ads ---------------------------------------------------------------------

  /// Whether YouTube is playing an ad in place of our video. While it is, the
  /// player's input lock is lifted so the ad's Skip button can be tapped, the
  /// screen hides the mask, subtitles and controls (a back button and a small "Ad"
  /// label stay), and the session neither logs progress nor applies speed,
  /// auto-pause or loop. Everything comes back when the ad is over.
  bool get adShowing => ads.showing;

  /// Reads the player for the ad detector. Never throws.
  Future<void> _probeAd() async {
    if (_disposed || _probing) return;
    final at = _clock.elapsed;
    AdSample? sample;
    if (kIsWeb) {
      final r = ytDirectRead(videoId);
      if (r != null) {
        sample = AdSample(
          at: at,
          state: PlayerState.fromCode(r.state),
          time: r.time,
          duration: r.duration,
          videoId: r.videoId,
        );
      }
    } else {
      _probing = true;
      try {
        final result = await controller.webViewController
            .runJavaScriptReturningResult(_nativeProbe)
            .timeout(const Duration(seconds: 2));
        sample = parseNativeAdProbe(at, result);
      } catch (_) {
        // The page or the player isn't ready yet.
      } finally {
        _probing = false;
      }
    }
    if (sample == null || _disposed) return;
    if (ads.add(sample)) _onAdChanged();
  }

  /// One script for the native webview: the same four readings as ytDirectRead.
  static const _nativeProbe =
      '(function(){try{var d=player.getVideoData()||{};return JSON.stringify({s:player.getPlayerState(),'
      "t:player.getCurrentTime(),d:player.getDuration(),v:d.video_id||''});}catch(e){return '';}})()";

  void _onAdChanged() {
    final ad = adShowing;
    _setInputLocked(!ad);
    if (!ad) {
      // Our video is back: our clock restarts, and the user's speed applies again.
      _lastTick = -1;
      rules.resetAfterSeek();
      _markYoutubeCentre();
      if (playing) {
        started = true;
        _ourPlaybackStarted();
      }
    }
    notifyListeners();
  }

  /// Lets taps reach the YouTube player and shows its UI (ads only), or keeps taps
  /// out and YouTube's UI hidden (see CroppedYoutubePlayerController).
  void _setInputLocked(bool locked) {
    if (kIsWeb) {
      ytSetInputLocked(videoId, locked);
      ytSetAd(videoId, !locked);
    } else {
      // The player page sets pointer-events on <html> from PlayerParams; the
      // player's iframe inherits it.
      controller.webViewController
          .runJavaScript(
            "document.documentElement.style.pointerEvents='${locked ? 'none' : 'auto'}';${adScript(!locked)}",
          )
          .catchError((Object _) {});
    }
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
    if (adShowing) return;
    if (cues.isEmpty) return seekBy(-5);
    // Restart the current sentence if we are more than 1.5 s into it.
    final i = index < 0 ? 0 : index;
    final target = (position - cues[i].start > 1.5 || i == 0) ? i : i - 1;
    await seekTo(cues[target].start);
    if (!playing) await controller.playVideo();
  }

  Future<void> nextSentence() async {
    if (adShowing) return;
    if (cues.isEmpty) return seekBy(5);
    final i = index + 1;
    if (i >= cues.length) return;
    await seekTo(cues[i].start);
    if (!playing) await controller.playVideo();
  }

  @override
  Future<void> replaySentence(int i) async {
    if (adShowing) return;
    if (i < 0 || i >= cues.length) return;
    await seekTo(cues[i].start);
    await controller.playVideo();
  }

  Future<void> setRate(double r) async {
    _rate = r;
    notifyListeners();
    if (adShowing) return; // applied when the ad is over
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

  /// Whether closing the open lookup resumes the video (it was playing when the
  /// lookup began).
  bool get resumesAfterLookup => _wasPlaying;

  bool _suspended = false;

  /// Another page covers the player (the notification prompt after a first
  /// Follow): a playing video pauses, and [resume] plays it again (QA round 7
  /// iPhone L6). A video the learner had paused stays paused.
  Future<void> suspend() async {
    if (_suspended || !playing) return;
    _suspended = true;
    await controller.pauseVideo();
  }

  /// The page over the player has gone: plays again what [suspend] paused.
  Future<void> resume() async {
    if (!_suspended) return;
    _suspended = false;
    if (_disposed) return;
    await controller.playVideo();
  }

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
    // A play issued right after a seek is sometimes dropped by the web player
    // (seen in Chrome: the video stayed paused after the word sheet closed).
    await Future<void>.delayed(const Duration(milliseconds: 700));
    if (_disposed || playing || playerState == PlayerState.buffering) return;
    await controller.playVideo();
  }

  Future<void> saveProgress() async {
    if (ads.suspect) return; // the position may be the ad's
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
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _centreTimer?.cancel();
    _centreChain?.cancel();
    _stallGrace?.cancel();
    _disposed = true;
    _lifecycle.dispose();
    _adTimer?.cancel();
    _ownSeek?.cancel();
    _jumpHold?.cancel();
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

/// Parses the native probe's result (see PlayerSession._nativeProbe): a JSON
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
