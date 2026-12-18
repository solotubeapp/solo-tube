import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../../theme/colors.dart';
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
  YoutubeSegmentAudio() {
    controller = YoutubePlayerController(
      params: const YoutubePlayerParams(
        showControls: false,
        showFullscreenButton: false,
        enableCaption: false,
        showVideoAnnotations: false,
        strictRelatedVideos: true,
        playsInline: true,
        enableKeyboard: false,
        pointerEvents: PointerEvents.none, // the dictation card sits on top
        interfaceLanguage: 'en',
      ),
    );
    _stateSub = controller.videoStateStream.listen(_onTick);
    _valueSub = controller.stream.listen(_onValue);
  }

  late final YoutubePlayerController controller;
  StreamSubscription<YoutubeVideoState>? _stateSub;
  StreamSubscription<YoutubePlayerValue>? _valueSub;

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
    if (_playing) await controller.pauseVideo();
    if (_cuedVideo != item.videoId) {
      _cuedVideo = item.videoId;
      _failed = false;
      await controller.cueVideoById(videoId: item.videoId, startSeconds: _from);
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
      await controller.loadVideoById(videoId: item.videoId, startSeconds: _from);
    } else {
      await controller.seekTo(seconds: _from, allowSeekAhead: true);
      await controller.playVideo();
    }
    await controller.setPlaybackRate(_slow ? dictationSlowRate : 1.0);
  }

  @override
  Future<void> stop() async {
    _wantPlaying = false;
    if (_playing) {
      _playing = false;
      _notify();
    }
    await controller.pauseVideo();
  }

  @override
  Future<void> setSlow(bool slow) async {
    _slow = slow;
    _notify();
    await controller.setPlaybackRate(slow ? dictationSlowRate : 1.0);
  }

  void _onTick(YoutubeVideoState s) {
    if (!_wantPlaying) return;
    final t = s.position.inMilliseconds / 1000;
    if (t >= _from - 0.3 && t <= _to) _inWindow = true;
    if (_inWindow && t >= _to) {
      _wantPlaying = false;
      controller.pauseVideo();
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
      controller.setPlaybackRate(_slow ? dictationSlowRate : 1.0);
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

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  Widget view() => YoutubePlayer(controller: controller, aspectRatio: 16 / 9, backgroundColor: StColors.black, enableFullScreenOnVerticalDrag: false);

  @override
  void dispose() {
    _disposed = true;
    _stateSub?.cancel();
    _valueSub?.cancel();
    unawaited(controller.close());
    super.dispose();
  }
}
