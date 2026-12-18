import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';

import '../../core/providers.dart';
import '../../models/clip.dart';
import '../../models/level.dart';
import '../../models/models.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import 'clip_logic.dart';
import 'clip_player.dart';
import 'clip_text.dart';
import 'clips_controller.dart';

/// Actions of one clip page, implemented by the feed (it owns the players).
class ClipActions {
  const ClipActions({
    required this.onWord,
    required this.onSpeed,
    required this.onSave,
    required this.onShare,
    required this.onFollow,
    required this.onWatchFull,
  });

  final void Function(Clip clip, String word, Cue cue, int wordIndex) onWord;
  final void Function(ClipPlayback playback) onSpeed;
  final void Function(Clip clip) onSave, onShare, onFollow, onWatchFull;
}

/// One clip as designed (Clips.png): the 16:9 video with its "Clip · 0:18 / 0:42" chip
/// and a thin progress bar, the previous / current / next lines with the Vietnamese
/// line in gold, the controls row, then channel, title and "Watch full video".
class ClipView extends ConsumerWidget {
  const ClipView({super.key, required this.clip, required this.playback, required this.actions, this.highlight});

  final Clip clip;

  /// Null while this page has no player (only the current and next clips do).
  final ClipPlayback? playback;
  final ClipActions actions;
  final String? highlight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(profileProvider.select((p) => p.nativeLang));
    final track = ref.watch(clipTrackProvider((clip.videoId, lang)));
    final window = ClipWindow(clip, track.value ?? const []);
    final pb = playback;
    final position = pb?.position ?? _FixedPosition(clip.startSec);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ClipVideo(clip: clip, playback: pb, window: window),
        ClipProgressBar(window: window, position: position),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 12),
            child: ClipRect(
              child: Align(
                alignment: Alignment.topLeft,
                child: track.hasError
                    ? const Text('Subtitles for this clip are not available right now.', style: TextStyle(fontSize: 14, color: StColors.muted))
                    : Consumer(
                        builder: (context, ref, _) {
                          final prefs = ref.watch(playerPrefsProvider);
                          final saved = savedWordKeys(ref.watch(savedWordsProvider));
                          return ClipLines(
                            window: window,
                            position: position,
                            showEn: prefs.showEn,
                            showTr: prefs.showNative,
                            savedWords: saved,
                            highlight: highlight,
                            scale: prefs.subSize,
                            onWord: (w, cue, i) => actions.onWord(clip, w, cue, i),
                          );
                        },
                      ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: _ControlsRow(clip: clip, playback: pb, actions: actions),
        ),
        const SizedBox(height: 22),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
          child: _ClipInfo(clip: clip, actions: actions),
        ),
      ],
    );
  }
}

class _ClipVideo extends StatelessWidget {
  const _ClipVideo({required this.clip, required this.playback, required this.window});
  final Clip clip;
  final ClipPlayback? playback;
  final ClipWindow window;

  @override
  Widget build(BuildContext context) {
    final pb = playback;
    return AspectRatio(
      aspectRatio: 16 / 9,
      child: ColoredBox(
        color: StColors.black,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (pb != null) pb.buildVideo(context),
            ListenableBuilder(
              listenable: pb ?? const AlwaysStoppedAnimation<double>(0),
              builder: (context, _) => _Mask(clip: clip, playback: pb),
            ),
            Positioned(
              left: 10,
              top: 10,
              child: IgnorePointer(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                  decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.6), borderRadius: BorderRadius.circular(6)),
                  child: pb == null
                      ? Text(clipChipLabel(0, clip.duration), style: _chipStyle)
                      : ValueListenableBuilder<double>(
                          valueListenable: pb.position,
                          builder: (context, t, _) => Text(clipChipLabel(window.elapsed(t), clip.duration), style: _chipStyle),
                        ),
                ),
              ),
            ),
            // On the web the YouTube iframe would swallow taps and drags: the
            // interceptor keeps them in Flutter (tap = play/pause, drag = next clip).
            Positioned.fill(
              child: PointerInterceptor(
                child: Semantics(
                  button: true,
                  label: 'Play or pause the clip',
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: pb == null
                        ? null
                        : () {
                            HapticFeedback.selectionClick();
                            pb.togglePlay();
                          },
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static const _chipStyle = TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Colors.white);
}

/// Covers YouTube's own chrome: the poster until the clip first plays (and on
/// error), black bands over the title and "More videos" strips while paused and for
/// a few seconds after every start, resume and loop (YouTube flashes its title bar
/// and logo then, even with controls off), the top band for the first seconds of the
/// first play (paid-promotion label), and the play / tap-to-play button. Taps never
/// reach YouTube (the iframe's input is locked on the web). A WebKit iPhone gate
/// checks this before every deploy (deploy/web-preview/e2e/yt-features.mjs).
class _Mask extends StatelessWidget {
  const _Mask({required this.clip, required this.playback});
  final Clip clip;
  final ClipPlayback? playback;

  @override
  Widget build(BuildContext context) {
    final pb = playback;
    final poster = pb == null || !pb.started || pb.failed;
    final paused = pb != null && pb.started && !pb.playing && !pb.failed;
    final playing = pb != null && pb.playing;
    final topBand = paused || (playing && (pb.recentlySeeked || pb.firstStartTop));
    final bottomBand = paused || (playing && pb.recentlySeeked);
    if (playing && !topBand) return const SizedBox.shrink();
    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (poster) ThumbImage(videoId: clip.videoId, url: clip.video.thumbnailUrl),
          if (topBand || bottomBand)
            LayoutBuilder(
              builder: (context, c) => Stack(
                children: [
                  if (topBand)
                    Positioned(
                      key: const ValueKey('clip-mask-top'),
                      left: 0,
                      right: 0,
                      top: 0,
                      height: c.maxHeight * 0.24,
                      child: const ColoredBox(color: Colors.black),
                    ),
                  if (bottomBand)
                    Positioned(
                      key: const ValueKey('clip-mask-bottom'),
                      left: 0,
                      right: 0,
                      bottom: 0,
                      height: c.maxHeight * 0.28,
                      child: const ColoredBox(color: Colors.black),
                    ),
                ],
              ),
            ),
          if (pb != null && pb.failed)
            Container(
              color: Colors.black.withValues(alpha: 0.6),
              alignment: Alignment.center,
              padding: const EdgeInsets.all(16),
              child: const Text(
                "This clip can't play here. Try the full video.",
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600),
              ),
            )
          else if (pb != null && (pb.needsTap || pb.userPaused || paused))
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 60,
                    height: 60,
                    decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.55), shape: BoxShape.circle),
                    child: const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 36),
                  ),
                  if (pb.needsTap) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.55), borderRadius: BorderRadius.circular(999)),
                      child: const Text(
                        'Tap to play with sound',
                        style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _ControlsRow extends ConsumerWidget {
  const _ControlsRow({required this.clip, required this.playback, required this.actions});
  final Clip clip;
  final ClipPlayback? playback;
  final ClipActions actions;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final prefs = ref.watch(playerPrefsProvider);
    final n = ref.read(playerPrefsProvider.notifier);
    ref.watch(savedClipsProvider);
    final saved = ref.read(savedClipsProvider.notifier).isSaved(clip);
    final pb = playback;
    return Row(
      children: [
        ClipControl(icon: Icons.replay_rounded, label: 'Replay clip', onTap: pb?.replay),
        const SizedBox(width: 6),
        ClipControl(text: '${_fmtRate(prefs.rate)}x', label: 'Playback speed', onTap: pb == null ? null : () => actions.onSpeed(pb)),
        const SizedBox(width: 6),
        ClipControl(
          text: 'EN',
          label: 'English subtitles',
          toggle: true,
          on: prefs.showEn,
          onTap: () => n.update(prefs.copyWith(showEn: !prefs.showEn)),
        ),
        const SizedBox(width: 6),
        ClipControl(
          text: 'VI',
          label: 'Vietnamese subtitles',
          toggle: true,
          on: prefs.showNative,
          onTap: () => n.update(prefs.copyWith(showNative: !prefs.showNative)),
        ),
        const Spacer(),
        ClipControl(
          icon: saved ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
          label: saved ? 'Remove from saved clips' : 'Save clip',
          toggle: true,
          on: saved,
          onTap: () => actions.onSave(clip),
        ),
        const SizedBox(width: 6),
        ClipControl(icon: Icons.ios_share_rounded, label: 'Share clip', onTap: () => actions.onShare(clip)),
      ],
    );
  }
}

String _fmtRate(double r) => r == r.roundToDouble() ? r.toStringAsFixed(0) : r.toString();

/// A 36 px control of the clip row: icon-only square, or a short text label; toggles
/// turn green when on.
class ClipControl extends StatelessWidget {
  const ClipControl({super.key, this.icon, this.text, required this.label, required this.onTap, this.toggle = false, this.on = false});
  final IconData? icon;
  final String? text;
  final String label;
  final VoidCallback? onTap;
  final bool toggle, on;

  @override
  Widget build(BuildContext context) {
    final active = toggle && on;
    final fg = active ? StColors.green : StColors.text;
    return Semantics(
      button: true,
      toggled: toggle ? on : null,
      label: label,
      excludeSemantics: true,
      child: Material(
        color: active ? StColors.greenDeep : StColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: active ? StColors.green : StColors.border),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap == null
              ? null
              : () {
                  HapticFeedback.selectionClick();
                  onTap!();
                },
          child: SizedBox(
            height: 36,
            width: text == null ? 36 : null,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: text == null ? 0 : 10),
              child: Center(
                child: text == null
                    ? Icon(icon, size: 18, color: fg)
                    : Text(
                        text!,
                        style: TextStyle(fontSize: 13, fontWeight: toggle ? FontWeight.w800 : FontWeight.w700, color: toggle && !on ? StColors.muted : fg),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ClipInfo extends ConsumerWidget {
  const _ClipInfo({required this.clip, required this.actions});
  final Clip clip;
  final ClipActions actions;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(clipFollowsProvider);
    final following = ref.read(clipFollowsProvider.notifier).isFollowing(clip);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            ChannelAvatar(channel: clip.channel, size: 32),
            const SizedBox(width: 8),
            // The name takes all the room the level chip and Follow leave (a Flexible
            // next to a Spacer would only get half of it).
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      clip.channel.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: StColors.text),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.45), borderRadius: BorderRadius.circular(6)),
                    child: Text(
                      cefrOf(clip.level),
                      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: Colors.white),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            _FollowPill(following: following, onTap: () => actions.onFollow(clip)),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          clip.title.isNotEmpty ? clip.title : clip.video.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 14, height: 1.4, color: StColors.text),
        ),
        const SizedBox(height: 8),
        Semantics(
          button: true,
          label: 'Watch full video, ${formatDuration(clip.video.durationSec)}',
          excludeSemantics: true,
          child: Material(
            color: Colors.black.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(10),
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => actions.onWatchFull(clip),
              child: SizedBox(
                height: 32,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.play_arrow_rounded, size: 14, color: StColors.text),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          'Watch full video · ${formatDuration(clip.video.durationSec)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: StColors.text),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _FollowPill extends StatelessWidget {
  const _FollowPill({required this.following, required this.onTap});
  final bool following;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 30,
    child: FilledButton.icon(
      onPressed: onTap,
      icon: following ? const Icon(Icons.check_rounded, size: 15) : const SizedBox.shrink(),
      label: Text(following ? 'Following' : 'Follow'),
      style: FilledButton.styleFrom(
        backgroundColor: following ? StColors.raised : StColors.text,
        foregroundColor: following ? StColors.text : StColors.bg,
        padding: EdgeInsets.only(left: following ? 10 : 14, right: 14),
        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, fontFamily: 'Inter'),
        shape: const StadiumBorder(),
      ),
    ),
  );
}

/// The position of a clip without a player yet: its start.
class _FixedPosition implements ValueListenable<double> {
  const _FixedPosition(this.value);
  @override
  final double value;
  @override
  void addListener(VoidCallback listener) {}
  @override
  void removeListener(VoidCallback listener) {}
}
