import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../../core/platform/youtube_embed.dart';
import 'dictation_items.dart';

/// Plays one sentence of a video: the audio of a dictation sentence is that stretch
/// of the YouTube video, played through the embedded player (hidden behind the
/// dictation card) from its start to its end, at normal or slow speed.
abstract class SegmentAudio implements Listenable {
  bool get playing;

  /// The video cannot be played (removed, private, embedding off).
  bool get failed;
  bool get slow;

  /// Gets the player ready for [item] (no sound yet).
  Future<void> prepare(DictationItem item);

  /// Plays the prepared sentence from its start.
  Future<void> play();
  Future<void> stop();
  Future<void> setSlow(bool slow);

  /// The player widget; it must stay mounted while this is used.
  Widget view();
  void dispose();
}

/// Slow speed for "0.75x".
const dictationSlowRate = 0.75;

/// Makes the audio player for a dictation screen (tests override it).
final segmentAudioFactoryProvider = Provider<SegmentAudio Function()>((ref) => YoutubeSegmentAudio.new);

class YoutubeSegmentAudio extends ChangeNotifier implements SegmentAudio {
  /// [embed] defaults to a hidden-chrome iframe player; seeks go through it so they
  /// work on the web too.
  YoutubeSegmentAudio({YoutubeEmbed? embed}) : embed = embed ?? IframeYoutubeEmbed(key: 'dictation-${_players++}') {
    _posSub = this.embed.positions.listen(_onTick);
    _valueSub = this.embed.values.listen(_onValue);
    _reloadSub = this.embed.reloads.listen((_) => unawaited(_recover()));
  }

  static int _players = 0; // a unique key per player (it names the player's frame)

  final YoutubeEmbed embed;
  StreamSubscription<double>? _posSub;
  StreamSubscription<YoutubePlayerValue>? _valueSub;
  StreamSubscription<void>? _reloadSub;

  DictationItem? _item;
  String? _cuedVideo;
  bool _playing = false, _failed = false, _slow = false, _disposed = false;

  // True once playback reached the sentence after play(): ticks from before the seek
  // landed must not stop it.
  bool _inWindow = false;
  bool _wantPlaying = false;
  PlayerState _lastState = PlayerState.unknown;

  /// A little air around the sentence so the first and last sounds are not clipped.
  static const _lead = 0.15, _tail = 0.35;

  @override
  bool get playing => _playing;
  @override
  bool get failed => _failed;
  @override
  bool get slow => _slow;

  double get _from => ((_item?.start ?? 0) - _lead).clamp(0, double.infinity).toDouble();
  double get _to => (_item?.end ?? 0) + _tail;

  @override
  Future<void> prepare(DictationItem item) async {
    _item = item;
    _wantPlaying = false;
    _inWindow = false;
    if (_playing) await embed.pause();
    if (_cuedVideo != item.videoId) {
      _cuedVideo = item.videoId;
      _failed = false;
      await embed.cue(item.videoId, startSeconds: _from);
    }
    _notify();
  }

  @override
  Future<void> play() async {
    final item = _item;
    if (item == null || _disposed) return;
    _wantPlaying = true;
    _inWindow = false;
    _playing = true; // optimistic: the button shows "playing" at once
    _notify();
    if (_cuedVideo != item.videoId) {
      _cuedVideo = item.videoId;
      await embed.load(item.videoId, startSeconds: _from);
    } else {
      // Replay, or the next sentence of the same video: back to its start.
      await embed.seekTo(_from);
      if (_disposed || !_wantPlaying) return;
      await embed.play();
    }
    if (_disposed) return;
    await embed.setRate(_slow ? dictationSlowRate : 1.0);
  }

  @override
  Future<void> stop() async {
    _wantPlaying = false;
    if (_playing) {
      _playing = false;
      _notify();
    }
    if (!_disposed) await embed.pause();
  }

  @override
  Future<void> setSlow(bool slow) async {
    _slow = slow;
    _notify();
    if (!_disposed) await embed.setRate(slow ? dictationSlowRate : 1.0);
  }

  void _onTick(double t) {
    if (!_wantPlaying || _disposed) return;
    if (t >= _from - 0.3 && t <= _to) _inWindow = true;
    if (_inWindow && t >= _to) {
      _wantPlaying = false;
      unawaited(embed.pause());
      _playing = false;
      _notify();
    }
  }

  void _onValue(YoutubePlayerValue v) {
    if (v.error != YoutubeError.none && !_failed) {
      _failed = true;
      _playing = false;
      _wantPlaying = false;
      _notify();
    }
    final nowPlaying = v.playerState == PlayerState.playing;
    if (nowPlaying && _wantPlaying) {
      // YouTube resets the speed when a video loads.
      unawaited(embed.setRate(_slow ? dictationSlowRate : 1.0));
    }
    if (v.playerState == _lastState) return;
    _lastState = v.playerState;
    // Paused or ended by YouTube once the sentence was playing (not the pause left
    // over from before the seek).
    if (_playing && _inWindow && (v.playerState == PlayerState.paused || v.playerState == PlayerState.ended)) {
      _playing = false;
      _wantPlaying = false;
      _notify();
    }
  }

  // The player's page loaded again, empty (its view was rebuilt elsewhere, e.g. a
  // rotation changed the layout): cue the sentence's video again; a sentence that
  // was playing stops (the learner plays it again).
  Future<void> _recover() async {
    final item = _item;
    if (_disposed || item == null) return;
    _lastState = PlayerState.unknown;
    _wantPlaying = false;
    _inWindow = false;
    _playing = false;
    _cuedVideo = item.videoId;
    _notify();
    await embed.cue(item.videoId, startSeconds: _from);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  Widget view() => embed.view();

  @override
  void dispose() {
    _disposed = true;
    _posSub?.cancel();
    _valueSub?.cancel();
    _reloadSub?.cancel();
    unawaited(embed.close());
    super.dispose();
  }
}
