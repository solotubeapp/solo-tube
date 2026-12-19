import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/core/platform/youtube_embed.dart';
import 'package:solo_tube/features/player/ad_detector.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

/// A YouTube player in memory: records the commands it gets and lets a test drive
/// the player's state and position like YouTube would.
class FakeEmbed implements YoutubeEmbed {
  final log = <String>[];
  final _values = StreamController<YoutubePlayerValue>.broadcast(sync: true);
  final _positions = StreamController<double>.broadcast(sync: true);
  final _reloads = StreamController<void>.broadcast(sync: true);
  bool closed = false;

  /// Whether a seek lands (reports the new position) at once, as a working player
  /// does. False models the broken web bridge: the command is lost.
  bool seeksLand = true;

  /// Whether play() starts playback at once.
  bool autoPlay = true;

  double position = 0;
  PlayerState state = PlayerState.unknown;

  @override
  Stream<YoutubePlayerValue> get values => _values.stream;
  @override
  Stream<double> get positions => _positions.stream;
  @override
  Stream<void> get reloads => _reloads.stream;

  /// The player's page loaded again, empty, and is ready for commands.
  void reloaded() {
    state = PlayerState.unknown;
    _reloads.add(null);
  }

  void setState(PlayerState s, {YoutubeError error = YoutubeError.none}) {
    state = s;
    _values.add(YoutubePlayerValue(playerState: s, error: error));
  }

  /// A position report from the player.
  void tick(double t) {
    position = t;
    _positions.add(t);
  }

  List<String> get seeks => [
    for (final l in log)
      if (l.startsWith('seek ')) l,
  ];

  @override
  Future<void> cue(String videoId, {double? startSeconds}) async {
    log.add('cue $videoId $startSeconds');
    position = startSeconds ?? 0;
    setState(PlayerState.cued);
  }

  @override
  Future<void> load(String videoId, {double? startSeconds}) async {
    log.add('load $videoId $startSeconds');
    position = startSeconds ?? 0;
    if (autoPlay) setState(PlayerState.playing);
  }

  @override
  Future<void> play() async {
    log.add('play');
    if (autoPlay && state != PlayerState.playing) setState(PlayerState.playing);
  }

  @override
  Future<void> pause() async {
    log.add('pause');
    if (state == PlayerState.playing) setState(PlayerState.paused);
  }

  @override
  Future<void> seekTo(double seconds) async {
    log.add('seek $seconds');
    // The player reports the new position a moment later.
    if (seeksLand) scheduleMicrotask(() => tick(seconds));
  }

  @override
  Future<void> setRate(double rate) async => log.add('rate $rate');

  @override
  void hideCaptions() => log.add('hideCaptions');

  @override
  Widget view() => const ColoredBox(color: Colors.black);

  /// What the player reports for the ad detector: the video it plays (empty:
  /// not known yet) and its duration (0: not known).
  String reportedVideoId = '';
  double reportedDuration = 0;

  /// The time of each reading (tests under fake time drive it); null: the caller's.
  Duration Function()? now;
  int readings = 0;

  @override
  Future<AdSample?> readPlayer(Duration at) async {
    readings++;
    return AdSample(at: now?.call() ?? at, state: state, time: position, duration: reportedDuration, videoId: reportedVideoId);
  }

  @override
  void setAd(bool ad) => log.add('ad $ad');

  @override
  Future<void> close() async {
    closed = true;
    await _values.close();
    await _positions.close();
    await _reloads.close();
  }
}
