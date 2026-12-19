import 'dart:async';

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/semantics.dart' show SemanticsService;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';

import '../../core/app_frame.dart';
import '../../core/providers.dart';
import '../../models/clip.dart';
import '../../models/level.dart';
import '../../models/models.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../../widgets/sheet_or_panel.dart' show sidePanelWidth;
import '../../widgets/sheets.dart' show SheetRoom;
import '../../widgets/speed_choices.dart';
import '../../widgets/tap_target.dart';
import '../player/player_screen.dart' show centreCoverSize;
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
class ClipView extends ConsumerStatefulWidget {
  const ClipView({super.key, required this.clip, required this.playback, required this.actions, this.highlight, this.linesRoom});

  final Clip clip;

  /// The current clip's page: told the room under its lines on a landscape page
  /// whose lines are under the video (a tablet held sideways), null otherwise. The
  /// feed's sheets (speed, word) stay below the lines there, as the player's do
  /// (QA round 8 iPad M2, L1).
  final ValueNotifier<double?>? linesRoom;

  /// Null while this page has no player (only the current and next clips do).
  final ClipPlayback? playback;
  final ClipActions actions;
  final String? highlight;

  @override
  ConsumerState<ClipView> createState() => _ClipViewState();
}

class _ClipViewState extends ConsumerState<ClipView> {
  // The video sits in a different place in the portrait and side-by-side layouts:
  // the key moves it there whole, so turning the phone never re-creates the player
  // (its frame would load again, empty: QA round 6 iPhone H1, Android N1).
  final _videoKey = GlobalKey(debugLabel: 'clip-video');

  /// A tablet held sideways with a word open: how much the video gives up so the
  /// word sheet below the lines has its least height (SheetRoom.minHeight; QA round
  /// 8 iPad L1). Grows from the measured room until it fits; back to 0 on close.
  double _shrink = 0;

  @override
  void initState() {
    super.initState();
    widget.linesRoom?.addListener(_onRoom);
  }

  @override
  void didUpdateWidget(ClipView old) {
    super.didUpdateWidget(old);
    if (old.linesRoom != widget.linesRoom) {
      old.linesRoom?.removeListener(_onRoom);
      widget.linesRoom?.addListener(_onRoom);
    }
    // A word opened: the room already measured may be short.
    if (old.highlight == null && widget.highlight != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _onRoom());
    }
  }

  @override
  void dispose() {
    widget.linesRoom?.removeListener(_onRoom);
    super.dispose();
  }

  void _onRoom() {
    final room = widget.linesRoom?.value;
    if (room == null || highlight == null || !mounted) return;
    final short = SheetRoom.minHeight - room;
    if (short > 0.5) setState(() => _shrink += short);
  }

  Clip get clip => widget.clip;
  ClipActions get actions => widget.actions;
  String? get highlight => widget.highlight;

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(profileProvider.select((p) => p.nativeLang));
    final track = ref.watch(clipTrackProvider((clip.videoId, lang)));
    final prefs = ref.watch(playerPrefsProvider);
    final window = ClipWindow(clip, track.value ?? const []);
    final pb = widget.playback;
    final position = pb?.position ?? _FixedPosition(clip.startSec);
    return LayoutBuilder(
      builder: (context, box) {
        final side = ClipLayout.isSideBySide(box.biggest);
        final captions = clipCaptionHeight(
          window,
          width: ClipLayout.captionWidth(box.biggest),
          scale: prefs.subSize,
          scaler: MediaQuery.textScalerOf(context),
          showEn: prefs.showEn,
          showTr: prefs.showNative,
        );
        final keepsRoom = !ClipLayout.isSideBySide(box.biggest) && box.biggest.width > box.biggest.height;
        if (highlight == null || !keepsRoom) _shrink = 0;
        final layout = ClipLayout.of(context, box.biggest, captions, shrink: _shrink);
        final compact = layout.compact;
        // Side by side with a word open: the word panel slides in from the left over
        // the paused video, and is wider than it on a phone; the lines start right of
        // it, so the one with the word is whole (QA round 7 iPhone L3).
        final padding = compact ? ClipLayout.compactCaptionPadding : ClipLayout.captionPadding;
        final clearOfPanel = side && highlight != null ? ClipLayout.panelOverlap(MediaQuery.sizeOf(context).width, layout.videoWidth) : 0.0;
        final video = SizedBox(
          key: _videoKey,
          height: layout.videoHeight,
          width: layout.videoWidth,
          child: _ClipVideo(clip: clip, playback: pb, window: window),
        );
        final lines = Padding(
          padding: padding.copyWith(left: padding.left + clearOfPanel),
          child: ClipRect(
            child: Align(
              // A tablet's page has room to spare under the lines: they sit in the
              // middle of it rather than leave a band of black above the controls
              // (QA round 5 iPad H2).
              alignment: FrameInfo.of(context).tablet && !compact ? Alignment.centerLeft : Alignment.topLeft,
              child: track.hasError
                  ? const Text('Subtitles for this clip are not available right now.', style: TextStyle(fontSize: 14, color: StColors.muted))
                  : Consumer(
                      builder: (context, ref, _) {
                        final saved = savedWordKeys(ref.watch(savedWordsProvider));
                        final room = widget.linesRoom;
                        if (room != null && !keepsRoom && room.value != null) {
                          SchedulerBinding.instance.addPostFrameCallback((_) => room.value = null);
                        }
                        final screenHeight = MediaQuery.sizeOf(context).height;
                        return _ReportBottom(
                          onBottom: room == null || !keepsRoom ? null : (bottom) => room.value = math.max(0, screenHeight - bottom),
                          child: ClipLines(
                          window: window,
                          position: position,
                          showEn: prefs.showEn,
                          showTr: prefs.showNative,
                          savedWords: saved,
                          highlight: highlight,
                          scale: prefs.subSize,
                          onWord: (w, cue, i) => actions.onWord(clip, w, cue, i),
                          ),
                        );
                      },
                    ),
            ),
          ),
        );
        final controls = Padding(
          // The touch targets reach 4 px past the chips: the chips stay 16 px in.
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: _ControlsRow(clip: clip, playback: pb, actions: actions),
        );
        if (side) {
          // A phone held sideways: the video and its channel on the left, the lines,
          // controls and "Watch full video" beside them (QA round 5 M2: under the
          // video they were off screen).
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: layout.videoWidth,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  // The progress bar runs the video's width from its left edge, not
                  // out from the middle (QA round 8 Android L2).
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ColoredBox(color: StColors.black, child: video),
                    ClipProgressBar(window: window, position: position),
                    const SizedBox(height: ClipLayout.sideChannelGap),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: _ChannelRow(clip: clip, actions: actions),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: lines),
                    controls,
                    const SizedBox(height: ClipLayout.compactInfoGap),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, ClipLayout.compactBottom),
                      child: _ClipInfo(clip: clip, actions: actions, compact: true, titleLines: layout.titleLines, channel: false),
                    ),
                  ],
                ),
              ),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Narrower than the screen when the captions need the room (small
            // phones): black on both sides, like a letterboxed video.
            ColoredBox(
              color: StColors.black,
              child: Center(child: video),
            ),
            ClipProgressBar(window: window, position: position),
            Expanded(child: lines),
            controls,
            SizedBox(height: compact ? ClipLayout.compactInfoGap : ClipLayout.infoGap),
            Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, compact ? ClipLayout.compactBottom : ClipLayout.bottom),
              child: _ClipInfo(clip: clip, actions: actions, compact: compact, titleLines: layout.titleLines),
            ),
          ],
        );
      },
    );
  }
}

/// How a clip page shares its height (QA round 4 #1). The captions are the point
/// of Clips, so they get room for the clip's tallest English + Vietnamese line
/// first ([clipCaptionHeight]): on a short screen (iPhone SE, iPhone 8 in Safari)
/// the spacing tightens, the clip title keeps one line and the video gets smaller
/// (letterboxed, at least half its full height). Taller screens keep the designed
/// layout with a full-width video.
///
/// A page much wider than tall (a phone held sideways) puts the video on the
/// left half and the rest beside it ([isSideBySide]).
class ClipLayout {
  const ClipLayout._(this.videoHeight, this.compact, this.titleLines, {this.side = false, this.channelHeight = 0});

  final double videoHeight;
  final bool compact;

  /// Lines of the clip title under the channel: 2, 1 on a short screen, none when
  /// even that would cut the captions (very large text).
  final int titleLines;

  /// The video on the left, the rest beside it.
  final bool side;

  /// Side by side: the height of the channel row under the video.
  final double channelHeight;

  double get videoWidth => videoHeight * 16 / 9;

  static const captionPadding = EdgeInsets.fromLTRB(20, 24, 20, 12);
  static const compactCaptionPadding = EdgeInsets.fromLTRB(20, 10, 20, 6);
  static const infoGap = 22.0, compactInfoGap = 8.0;
  static const bottom = 20.0, compactBottom = 10.0;
  static const minVideoFactor = 0.5;
  static const progress = 3.0;

  /// Side by side: the gap between the video and the channel row under it.
  static const sideChannelGap = 8.0;

  /// Pages at least this many times as wide as tall are laid out side by side.
  static const sideBySideAspect = 1.6;

  static bool isSideBySide(Size size) => size.height.isFinite && size.width >= size.height * sideBySideAspect;

  /// Side by side, how far the word panel (opened from the left of a [window]
  /// wide screen) reaches past a [videoWidth] wide video column: the lines move
  /// right by that much while it is open.
  static double panelOverlap(double window, double videoWidth) => math.max(0, sidePanelWidth(window) - videoWidth);

  /// The width the caption lines get on a page of [size].
  static double captionWidth(Size size) => (isSideBySide(size) ? size.width / 2 : size.width) - captionPadding.horizontal;

  /// The page's layout for its [size], when the current lines need [captions]
  /// pixels.
  ///
  /// [shrink]: how much shorter the video is made (upright layouts only, never below
  /// half its full height), so the lines move up: a word sheet kept below them has
  /// room (see ClipView.linesRoom).
  static ClipLayout of(BuildContext context, Size size, double captions, {double shrink = 0}) {
    final scaler = MediaQuery.textScalerOf(context);
    final tap = minTapTarget(context);
    final titleLine = scaler.scale(14) * 1.4;
    // The channel row (Follow's touch target), the title, "Watch full video".
    double info(int titleLines, double gaps) => tap + (titleLines > 0 ? gaps + titleLines * titleLine : 0) + gaps + tap;
    double rest(int titleLines) => compactCaptionPadding.vertical + captions + tap + compactInfoGap + info(titleLines, 4) + compactBottom;
    if (isSideBySide(size)) {
      // Left: the video, its progress bar and the channel row. Right: the lines,
      // the controls, the title if there is room, and "Watch full video".
      final video = math.min(size.width / 2 * 9 / 16, size.height - progress - sideChannelGap - tap - compactBottom);
      final right = compactCaptionPadding.vertical + captions + tap + compactInfoGap + tap + compactBottom;
      final lines = size.height - right >= titleLine + 4 ? 1 : 0;
      return ClipLayout._(video, true, lines, side: true, channelHeight: tap);
    }
    final full = size.width * 9 / 16;
    final normal = full + progress + captionPadding.vertical + captions + tap + infoGap + info(2, 8) + bottom;
    double shrunk(double video) => shrink <= 0 ? video : math.max(math.min(video, full * minVideoFactor), video - shrink);
    if (!size.height.isFinite || size.height >= normal) return ClipLayout._(shrunk(full), false, 2);
    final lines = size.height - progress - rest(1) >= full * minVideoFactor ? 1 : 0;
    final video = (size.height - progress - rest(lines)).clamp(full * minVideoFactor, full);
    return ClipLayout._(shrunk(video.toDouble()), true, lines);
  }

  /// Where the video is drawn on a page of [size] (side by side, the video, its
  /// progress bar and the channel row are centered together on the left).
  Rect videoRect(Size size) => side
      ? Rect.fromLTWH(0, (size.height - videoHeight - progress - sideChannelGap - channelHeight) / 2, videoWidth, videoHeight)
      : Rect.fromLTWH((size.width - videoWidth) / 2, 0, videoWidth, videoHeight);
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
            if (pb != null) _AdAnnouncer(playback: pb),
            ListenableBuilder(
              listenable: pb ?? const AlwaysStoppedAnimation<double>(0),
              builder: (context, _) {
                final ad = pb != null && pb.adShowing;
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    Positioned(
                      left: 10,
                      top: 10,
                      child: IgnorePointer(
                        // During an ad: "Ad" in place of the clip's time, which stands
                        // still. Not in the semantics tree (a node over the picture takes
                        // the ad's taps on the web): the ad is announced instead.
                        child: ExcludeSemantics(
                          excluding: ad,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                            decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.6), borderRadius: BorderRadius.circular(6)),
                            child: ad
                                ? const Text('Ad · Your clip continues after it', key: ValueKey('clip-ad-label'), style: _chipStyle)
                                : pb == null
                                ? Text(clipChipLabel(0, clip.duration), style: _chipStyle)
                                : ValueListenableBuilder<double>(
                                    valueListenable: pb.position,
                                    builder: (context, t, _) => Text(clipChipLabel(window.elapsed(t), clip.duration), style: _chipStyle),
                                  ),
                          ),
                        ),
                      ),
                    ),
                    // On the web the YouTube iframe would swallow taps and drags: the
                    // interceptor keeps them in Flutter (tap = play/pause, drag = next
                    // clip). During an ad the taps are YouTube's (its Skip button).
                    if (!ad)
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
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  static const _chipStyle = TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Colors.white);
}

/// What the clip draws over the video: the poster until the clip first plays (and
/// on error), and the play / tap-to-play button. YouTube's title bar, "More
/// videos" row and logo never need covering: the player page turns them off in
/// the app and crops them off on the web (CroppedYoutubePlayerController). On the
/// web YouTube's centre play/pause disc can still show for a few seconds after a
/// start, resume or loop, and while paused: the clip's own button, opaque and
/// larger, stands over it then. Taps never reach YouTube (the iframe's input is
/// locked on the web).
class _Mask extends StatelessWidget {
  const _Mask({required this.clip, required this.playback});
  final Clip clip;
  final ClipPlayback? playback;

  @override
  Widget build(BuildContext context) {
    final pb = playback;
    // An ad: YouTube's own UI must show, and nothing of ours over it.
    if (pb != null && pb.adShowing) return const SizedBox.shrink();
    final poster = pb == null || !pb.started || pb.failed;
    final paused = pb != null && pb.started && !pb.playing && !pb.failed;
    final playing = pb != null && pb.playing;
    final centre = pb != null && playing && pb.youtubeCentreUp;
    if (playing && !centre) return const SizedBox.shrink();
    // On the web the button stands over YouTube's own centre disc: opaque, and as
    // big as that disc is in a player this wide (QA round 8 iPad M3).
    final web = ClipPlayback.web;
    return LayoutBuilder(builder: (context, box) => _build(pb, poster, paused, centre, web, clipCentreSize(box.maxWidth)));
  }

  Widget _build(ClipPlayback? pb, bool poster, bool paused, bool centre, bool web, double size) {
    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (poster) ThumbImage(videoId: clip.videoId, url: clip.video.thumbnailUrl),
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
          else if (pb != null && (pb.needsTap || pb.userPaused || paused || centre))
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    key: const ValueKey('clip-centre-button'),
                    width: size,
                    height: size,
                    decoration: BoxDecoration(
                      color: web ? Colors.black : Colors.black.withValues(alpha: 0.55),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      centre ? Icons.pause_rounded : Icons.play_arrow_rounded,
                      color: Colors.white,
                      size: web ? size * 0.55 : 36,
                    ),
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

/// The clip's centre button in a [videoWidth] wide video: on the web the size of
/// the cover over YouTube's centre control (see centreCoverSize), else 60.
double clipCentreSize(double videoWidth) => ClipPlayback.web ? centreCoverSize(videoWidth) : 60;

/// Tells a screen reader when an ad starts in place of the clip.
class _AdAnnouncer extends StatefulWidget {
  const _AdAnnouncer({required this.playback});
  final ClipPlayback playback;

  @override
  State<_AdAnnouncer> createState() => _AdAnnouncerState();
}

class _AdAnnouncerState extends State<_AdAnnouncer> {
  bool _ad = false;

  @override
  void initState() {
    super.initState();
    _ad = widget.playback.adShowing;
    widget.playback.addListener(_changed);
  }

  @override
  void didUpdateWidget(_AdAnnouncer old) {
    super.didUpdateWidget(old);
    if (old.playback != widget.playback) {
      old.playback.removeListener(_changed);
      widget.playback.addListener(_changed);
    }
  }

  void _changed() {
    if (widget.playback.disposed) return;
    final ad = widget.playback.adShowing;
    if (ad == _ad) return;
    _ad = ad;
    if (ad && mounted) unawaited(SemanticsService.sendAnnouncement(View.of(context), clipAdNotice, TextDirection.ltr));
  }

  @override
  void dispose() {
    widget.playback.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// Tells [onBottom] where its child's bottom edge is on screen, after each frame
/// that moved it.
class _ReportBottom extends SingleChildRenderObjectWidget {
  const _ReportBottom({required this.onBottom, required super.child});
  final void Function(double bottom)? onBottom;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderReportBottom(onBottom);

  @override
  void updateRenderObject(BuildContext context, _RenderReportBottom renderObject) => renderObject.onBottom = onBottom;
}

class _RenderReportBottom extends RenderProxyBox {
  _RenderReportBottom(this._onBottom);
  void Function(double bottom)? _onBottom;
  double? _last;

  set onBottom(void Function(double bottom)? f) {
    if (f == _onBottom) return;
    _onBottom = f;
    _last = null;
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    final f = _onBottom;
    if (f == null) return;
    final bottom = localToGlobal(Offset(0, size.height)).dy;
    if (bottom == _last) return;
    _last = bottom;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (attached && _onBottom == f) f(bottom);
    });
  }
}

/// What a screen reader hears when an ad starts in place of a clip.
const clipAdNotice = 'Ad playing. Your clip continues after it.';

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
        ClipControl(text: '${formatRate(prefs.rate)}x', label: 'Playback speed', onTap: pb == null ? null : () => actions.onSpeed(pb)),
        ClipControl(
          text: 'EN',
          label: 'English subtitles',
          toggle: true,
          on: prefs.showEn,
          onTap: () => n.update(prefs.copyWith(showEn: !prefs.showEn)),
        ),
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
        ClipControl(icon: Icons.ios_share_rounded, label: 'Share clip', onTap: () => actions.onShare(clip)),
      ],
    );
  }
}


/// A 36 px control of the clip row (in a full-size touch target): icon-only square,
/// or a short text label; toggles turn green when on.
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
    final tap = onTap == null
        ? null
        : () {
            HapticFeedback.selectionClick();
            onTap!();
          };
    // 36 px to look at, a full-size touch target around it (QA round 4 #21).
    return TapTarget(
      label: label,
      toggled: toggle ? on : null,
      onTap: tap,
      child: Material(
        color: active ? StColors.greenDeep : StColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: active ? StColors.green : StColors.border),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: tap,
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

class _ClipInfo extends StatelessWidget {
  const _ClipInfo({required this.clip, required this.actions, this.compact = false, this.titleLines = 2, this.channel = true});
  final Clip clip;
  final ClipActions actions;

  /// Short screen ([ClipLayout]): tighter gaps, a shorter title.
  final bool compact;
  final int titleLines;

  /// Whether the channel row leads (side by side it sits under the video instead).
  final bool channel;

  @override
  Widget build(BuildContext context) {
    final gap = SizedBox(height: compact ? 4 : 8);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (channel) _ChannelRow(clip: clip, actions: actions),
        if (titleLines > 0) ...[
          if (channel) gap,
          Text(
            clip.title.isNotEmpty ? clip.title : clip.video.title,
            maxLines: titleLines,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 14, height: 1.4, color: StColors.text),
          ),
        ],
        if (channel || titleLines > 0) gap,
        _WatchFull(clip: clip, actions: actions),
      ],
    );
  }
}

/// The channel's avatar, name and level, and Follow.
class _ChannelRow extends ConsumerWidget {
  const _ChannelRow({required this.clip, required this.actions});
  final Clip clip;
  final ClipActions actions;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(clipFollowsProvider);
    final following = ref.read(clipFollowsProvider.notifier).isFollowing(clip);
    return Row(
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
    );
  }
}

/// "Watch full video · 15:17": opens the clip's video in the player.
class _WatchFull extends StatelessWidget {
  const _WatchFull({required this.clip, required this.actions});
  final Clip clip;
  final ClipActions actions;

  @override
  Widget build(BuildContext context) => TapTarget(
    label: 'Watch full video, ${formatDuration(clip.video.durationSec)}',
    width: false,
    onTap: () => actions.onWatchFull(clip),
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
  );
}

class _FollowPill extends StatelessWidget {
  const _FollowPill({required this.following, required this.onTap});
  final bool following;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => TapTarget(
    label: following ? 'Following' : 'Follow',
    width: false,
    onTap: onTap,
    child: SizedBox(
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
