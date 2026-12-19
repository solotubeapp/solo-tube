import 'dart:async';

import 'package:flutter/services.dart' show AssetBundle, rootBundle;
import 'package:material_ui/material_ui.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../../theme/colors.dart';
import '../../features/player/ad_detector.dart';
import '../../features/player/cropped_player.dart';
import 'yt_direct.dart' as direct;
import 'app_platform.dart';

/// The player page template the app's players load on first use (see
/// CroppedYoutubePlayerController).
const playerHtmlAsset = playerPageAsset;

/// Reads [playerHtmlAsset] once at start (web): the bundle keeps it, so a player
/// opened later while offline doesn't throw an uncaught "asset does not exist" error
/// from inside the package. Never fails.
Future<void> precachePlayerHtml([AssetBundle? bundle]) async {
  try {
    await (bundle ?? rootBundle).loadString(playerHtmlAsset);
  } catch (_) {
    // Offline at start: the player explains it is offline anyway.
  }
}

/// Calls `player.<method>(args...)` on the web player whose controller key is [key];
/// false when that player isn't reachable (yet). See [direct.ytDirectCall].
typedef YtDirectCall = bool Function(String key, String method, List<Object> args);

/// The commands that youtube_player_iframe's bridge gets wrong on the web, made to
/// work on every platform.
///
/// On the web the plugin (6.0.4) posts each call as a string that the player page
/// parses with `JSON.parse(args)`, so a call with two arguments
/// (`player.seekTo(12.5, true)`) throws and does nothing, and a script that isn't a
/// single `player.method(arg)` call is refused. There the player is called directly
/// (same-origin frame, [direct.ytDirectCall]); when it isn't reachable yet, the
/// bridge gets one-argument calls, which its parser accepts. Native builds use the
/// bridge as it is.
class YtCommands {
  YtCommands({
    required this.key,
    required this._bridgeSeek,
    required this._bridgeRun,
    bool? web,
    YtDirectCall directCall = direct.ytDirectCall,
    void Function(String key) lockInput = direct.ytLockInput,
  }) : _web = web ?? AppPlatform.isWeb,
       _direct = directCall,
       _lock = lockInput;

  /// The key of the player's controller (it names the player's element on the web).
  final String key;
  final Future<void> Function(double seconds) _bridgeSeek;
  final Future<void> Function(String javaScript) _bridgeRun;
  final bool _web;
  final YtDirectCall _direct;
  final void Function(String key) _lock;

  /// Seeks to [seconds], fetching unbuffered video when needed.
  Future<void> seekTo(double seconds) async {
    if (!_web) return _bridgeSeek(seconds);
    if (_direct(key, 'seekTo', [seconds, true])) return;
    await _run('player.seekTo($seconds)'); // the one-argument form gets through the bridge
  }

  /// Unloads YouTube's caption module: our own bilingual lines replace it, and some
  /// videos turn the creator's captions on despite cc_load_policy=0.
  Future<void> hideCaptions() async {
    if (!_web) return _run('try{player.unloadModule("captions");player.unloadModule("cc");}catch(e){}');
    for (final module in const ['captions', 'cc']) {
      if (!_direct(key, 'unloadModule', [module])) await _run('player.unloadModule("$module")');
    }
  }

  /// Web: the player's iframe ignores all touch and mouse input, so YouTube never
  /// wakes its own UI (title bar, "More videos", logo) on a tap; the app's overlay
  /// takes input. Native builds already keep input in the overlay.
  void lockInput() {
    if (_web) _lock(key);
  }

  Future<void> _run(String js) async {
    try {
      await _bridgeRun(js);
    } catch (_) {
      // The player is gone (closed) or not loaded yet: nothing to do.
    }
  }
}

/// What the clip player and dictation need from an embedded YouTube player: its
/// state and position, and commands that work the same on web and native. Tests
/// replace it with a fake.
abstract interface class YoutubeEmbed {
  /// Player state and errors (several updates per change are possible).
  Stream<YoutubePlayerValue> get values;

  /// Playback position in seconds, several times a second while playing.
  Stream<double> get positions;

  Future<void> cue(String videoId, {double? startSeconds});
  Future<void> load(String videoId, {double? startSeconds});
  Future<void> play();
  Future<void> pause();
  Future<void> seekTo(double seconds);
  Future<void> setRate(double rate);

  /// Hides YouTube's captions now and again shortly after (YouTube loads the module
  /// a moment after playback starts). Call when playback starts.
  void hideCaptions();

  /// The video surface (16:9, black background).
  Widget view();
  Future<void> close();

  /// One reading of the player for an [AdDetector], taken at [at]; null while the
  /// player can't be read. Never throws.
  Future<AdSample?> readPlayer(Duration at);

  /// An ad plays ([ad] true): YouTube's UI shows (the crop is lifted) and taps
  /// reach the player, so its Skip button works; false puts both back.
  void setAd(bool ad);

  /// The player's page was loaded again, empty: its [view] was built anew in
  /// another place of the tree, which reloads the page (an iframe on the web).
  /// Fired once the new page's player takes commands; the owner cues its video
  /// again (where it was) and resumes it if it was playing.
  Stream<void> get reloads;
}

/// The commands of [YoutubeEmbed] made safe to fire and forget: a player that
/// isn't reachable never throws at the caller, and a video cued while the player
/// couldn't load is cued again when it is played.
///
/// Why: youtube_player_iframe gives up on a command when the player isn't ready
/// within 30 s (TimeoutException). The next clip's player is created ahead of time,
/// but on the web its frame only loads once its page is on screen, so a clip watched
/// for more than 30 s made the next one lose its cue: swiped to, it stayed black.
mixin ResilientEmbedCommands implements YoutubeEmbed {
  @protected
  Future<void> rawCue(String videoId, double? startSeconds);
  @protected
  Future<void> rawLoad(String videoId, double? startSeconds);
  @protected
  Future<void> rawPlay();
  @protected
  Future<void> rawPause();
  @protected
  Future<void> rawSeek(double seconds);
  @protected
  Future<void> rawRate(double rate);

  /// The player was closed: commands are dropped.
  @protected
  bool get isClosed;

  String? _video;
  double? _start;
  bool _cueLost = false;

  /// Whether the last cue didn't reach the player (it is sent again on play).
  @visibleForTesting
  bool get cueLost => _cueLost;

  @override
  Future<void> cue(String videoId, {double? startSeconds}) {
    _video = videoId;
    _start = startSeconds;
    _cueLost = false;
    return _guard(() => rawCue(videoId, startSeconds), lost: true);
  }

  @override
  Future<void> load(String videoId, {double? startSeconds}) {
    _video = videoId;
    _start = startSeconds;
    _cueLost = false;
    return _guard(() => rawLoad(videoId, startSeconds), lost: true);
  }

  @override
  Future<void> play() {
    final v = _video;
    if (_cueLost && v != null) {
      _cueLost = false;
      return _guard(() => rawLoad(v, _start), lost: true);
    }
    return _guard(rawPlay);
  }

  @override
  Future<void> pause() => _guard(rawPause);

  @override
  Future<void> seekTo(double seconds) {
    if (_cueLost) {
      _start = seconds; // the video loads there when played
      return Future.value();
    }
    return _guard(() => rawSeek(seconds));
  }

  @override
  Future<void> setRate(double rate) => _guard(() => rawRate(rate));

  Future<void> _guard(Future<void> Function() command, {bool lost = false}) async {
    if (isClosed) return;
    try {
      await command();
    } on TimeoutException catch (e) {
      debugPrint('youtube: player not ready ($e)');
      if (lost) _cueLost = true;
    } catch (e) {
      if (!isClosed) debugPrint('youtube: command failed ($e)');
    }
  }
}

/// [YoutubeEmbed] on youtube_player_iframe, with YouTube's own controls, captions,
/// annotations and keyboard off, and input kept away from the iframe (the app's
/// overlay sits on top).
class IframeYoutubeEmbed with ResilientEmbedCommands {
  /// [key] must be unique among the players on screen (it names the player's frame).
  /// [playerReady] and [playerView] replace the real page check and player widget
  /// in tests.
  IframeYoutubeEmbed({
    required String key,
    @visibleForTesting Future<bool> Function()? playerReady,
    @visibleForTesting this._playerView,
  }) : _key = key {
    _playerReady = playerReady ?? _defaultPlayerReady;
    // Keeps YouTube's own UI out of sight without covering the video.
    controller = CroppedYoutubePlayerController(params: params, key: key);
    commands = YtCommands(
      key: key,
      bridgeSeek: (t) => controller.seekTo(seconds: t, allowSeekAhead: true),
      bridgeRun: (js) => controller.webViewController.runJavaScript(js),
    );
    // YouTube's frame is created late and replaced on some loads: lock it whenever
    // the player reports a new state (cheap, idempotent).
    _lockSub = controller.stream.listen((v) {
      if (v.playerState == _state) return;
      _state = v.playerState;
      commands.lockInput();
    });
  }

  static const params = YoutubePlayerParams(
    showControls: false,
    showFullscreenButton: false,
    enableCaption: false,
    showVideoAnnotations: false,
    strictRelatedVideos: true,
    playsInline: true,
    enableKeyboard: false,
    pointerEvents: PointerEvents.none,
    interfaceLanguage: 'en',
  );

  final String _key;
  final Widget Function()? _playerView;
  late final YoutubePlayerController controller;
  late final YtCommands commands;
  late final Future<bool> Function() _playerReady;
  final _reloads = StreamController<void>.broadcast();
  int _mounts = 0;
  int _reloadWatch = 0;

  /// How often, and how long, a reloaded page is checked for a ready player.
  @visibleForTesting
  static Duration reloadPoll = const Duration(milliseconds: 250);
  static const _reloadChecks = 80; // 20 s

  @override
  Stream<void> get reloads => _reloads.stream;

  // The player's view was mounted. The first time is the page's first load; after
  // that, the plugin has loaded the page again (YoutubePlayer.initState), and the
  // video it had is gone.
  void _viewMounted() {
    if (_mounts++ == 0 || _closed) return;
    unawaited(_watchReload(++_reloadWatch));
  }

  Future<void> _watchReload(int watch) async {
    for (var i = 0; i < _reloadChecks; i++) {
      await Future<void>.delayed(reloadPoll);
      if (_closed || watch != _reloadWatch) return;
      if (await _playerReady()) {
        if (!_closed && watch == _reloadWatch) _reloads.add(null);
        return;
      }
    }
  }

  // Whether the (new) page's player takes commands.
  Future<bool> _defaultPlayerReady() async {
    if (AppPlatform.isWeb) {
      final r = direct.ytDirectRead(_key);
      return r != null && r.state != -2; // -2: getPlayerState not there yet
    }
    try {
      final r = await controller.webViewController.runJavaScriptReturningResult(
        "(typeof player!=='undefined'&&player&&typeof player.getPlayerState==='function')?1:0",
      );
      return '$r' == '1' || r == true;
    } catch (_) {
      return false;
    }
  }
  StreamSubscription<YoutubePlayerValue>? _lockSub;
  PlayerState _state = PlayerState.unknown;
  final _timers = <Timer>[];
  bool _closed = false;

  @override
  Stream<YoutubePlayerValue> get values => controller.stream;

  @override
  Stream<double> get positions => controller.videoStateStream.map((s) => s.position.inMilliseconds / 1000);

  @override
  Future<void> rawCue(String videoId, double? startSeconds) => controller.cueVideoById(videoId: videoId, startSeconds: startSeconds);

  @override
  Future<void> rawLoad(String videoId, double? startSeconds) => controller.loadVideoById(videoId: videoId, startSeconds: startSeconds);

  @override
  Future<void> rawPlay() => controller.playVideo();

  @override
  Future<void> rawPause() => controller.pauseVideo();

  @override
  Future<void> rawSeek(double seconds) => commands.seekTo(seconds);

  @override
  Future<void> rawRate(double rate) => controller.setPlaybackRate(rate);

  @override
  bool get isClosed => _closed;

  @override
  void hideCaptions() {
    if (_closed) return;
    _timers.removeWhere((t) => !t.isActive);
    void run() {
      if (!_closed) unawaited(commands.hideCaptions());
    }

    run();
    _timers
      ..add(Timer(const Duration(milliseconds: 1500), run))
      ..add(Timer(const Duration(seconds: 4), run));
  }

  @override
  Future<AdSample?> readPlayer(Duration at) async {
    if (_closed) return null;
    if (AppPlatform.isWeb) {
      final r = direct.ytDirectRead(_key);
      if (r == null) return null;
      return AdSample(at: at, state: PlayerState.fromCode(r.state), time: r.time, duration: r.duration, videoId: r.videoId);
    }
    try {
      final result = await controller.webViewController.runJavaScriptReturningResult(nativeAdProbe).timeout(const Duration(seconds: 2));
      return parseNativeAdProbe(at, result);
    } catch (_) {
      return null; // the page or the player isn't ready yet
    }
  }

  @override
  void setAd(bool ad) {
    if (_closed) return;
    if (AppPlatform.isWeb) {
      direct.ytSetInputLocked(_key, !ad);
      direct.ytSetAd(_key, ad);
      return;
    }
    // The player page sets pointer-events on <html> (the player's iframe inherits it).
    unawaited(
      controller.webViewController
          .runJavaScript("document.documentElement.style.pointerEvents='${ad ? 'auto' : 'none'}';${adScript(ad)}")
          .catchError((Object _) {}),
    );
  }

  @override
  // autoFullScreen off: a landscape window (tablet, foldable) must not turn clips fullscreen.
  Widget view() => _EmbedView(
    onMount: _viewMounted,
    child: _playerView?.call() ?? YoutubePlayer(controller: controller, aspectRatio: 16 / 9, backgroundColor: StColors.black, enableFullScreenOnVerticalDrag: false, autoFullScreen: false),
  );

  @override
  Future<void> close() async {
    _closed = true;
    for (final t in _timers) {
      t.cancel();
    }
    await _lockSub?.cancel();
    await _reloads.close();
    await controller.close();
  }
}

/// Tells its embed each time the player's view is mounted (see [IframeYoutubeEmbed.reloads]).
class _EmbedView extends StatefulWidget {
  const _EmbedView({required this.onMount, required this.child});
  final VoidCallback onMount;
  final Widget child;

  @override
  State<_EmbedView> createState() => _EmbedViewState();
}

class _EmbedViewState extends State<_EmbedView> {
  @override
  void initState() {
    super.initState();
    widget.onMount();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
