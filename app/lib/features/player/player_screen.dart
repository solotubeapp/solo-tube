import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../../core/events.dart';
import '../../core/providers.dart';
import '../../models/level.dart';
import '../../models/models.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../home/feed_controller.dart';
import '../translate/word_sheet.dart';
import 'chrome_mask.dart';
import 'player_session.dart';
import 'subtitle_band.dart';
import 'transcript.dart';

class PlayerScreen extends ConsumerStatefulWidget {
  const PlayerScreen({super.key, required this.videoId, this.startAt = 0});
  final String videoId;
  final double startAt;

  @override
  ConsumerState<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends ConsumerState<PlayerScreen> {
  late final PlayerSession s;
  String? _lookupWord;
  bool _transcriptOpen = false;
  bool _following = false;
  bool _followKnown = false;
  late final Future<List<VideoCard>> _related;
  late final ProviderContainer _container;

  @override
  void initState() {
    super.initState();
    _container = ProviderScope.containerOf(context, listen: false);
    final prefs = ref.read(playerPrefsProvider);
    s = PlayerSession(
      videoId: widget.videoId,
      repo: ref.read(repositoryProvider),
      events: ref.read(eventsProvider),
      nativeLang: ref.read(profileProvider).nativeLang,
      rate: prefs.rate,
      startAt: widget.startAt,
    )..setAutoPause(prefs.autoPause);
    s.addListener(_onSession);
    _related = ref.read(repositoryProvider).related(widget.videoId).catchError((_) => <VideoCard>[]);
  }

  void _onSession() {
    if (!_followKnown && s.detail != null) {
      _followKnown = true;
      setState(() => _following = s.detail!.following);
    }
  }

  @override
  void dispose() {
    s.removeListener(_onSession);
    s.dispose();
    // Progress changed: refresh the continue bar and the feeds' progress lines.
    final container = _container;
    Future.microtask(() => container.invalidate(continueProvider));
    super.dispose();
  }

  /// Opens the word sheet. In fullscreen ([sheetContext] is the fullscreen overlay)
  /// it slides in as a side panel over the paused video, as designed.
  Future<void> _openWord(String word, String line, [BuildContext? sheetContext, bool fullscreen = false]) async {
    HapticFeedback.selectionClick();
    final at = s.cue?.start ?? s.position;
    final idx = s.index;
    setState(() => _lookupWord = word);
    await s.beginLookup();
    if (!mounted) return;
    var replayed = false;
    Widget sheet(BuildContext _) => WordSheet(
      word: word,
      sentence: line,
      videoId: widget.videoId,
      at: at,
      onReplay: () {
        replayed = true;
        s.replaySentence(idx);
      },
    );
    final ctx = sheetContext ?? context;
    if (!ctx.mounted) return;
    if (fullscreen) {
      await showGeneralDialog<void>(
        context: ctx,
        useRootNavigator: true,
        barrierDismissible: true,
        barrierLabel: 'Close',
        barrierColor: Colors.black.withValues(alpha: 0.35),
        transitionDuration: const Duration(milliseconds: 200),
        pageBuilder: (c, _, _) => Align(
          alignment: Alignment.centerRight,
          child: SizedBox(
            width: (MediaQuery.sizeOf(c).width * 0.45).clamp(300.0, 440.0),
            height: double.infinity,
            child: Material(
              color: Colors.transparent,
              child: SingleChildScrollView(child: sheet(c)),
            ),
          ),
        ),
        transitionBuilder: (c, a, _, child) => SlideTransition(
          position: Tween(
            begin: const Offset(1, 0),
            end: Offset.zero,
          ).animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)),
          child: child,
        ),
      );
    } else {
      await showModalBottomSheet<void>(
        context: ctx,
        isScrollControlled: true,
        barrierColor: Colors.black.withValues(alpha: 0.55),
        builder: sheet,
      );
    }
    if (!mounted) return;
    setState(() => _lookupWord = null);
    if (!replayed) await s.endLookup();
  }

  Future<void> _toggleFollow() async {
    final ch = s.detail?.card.channel;
    if (ch == null) return;
    HapticFeedback.lightImpact();
    final next = !_following;
    setState(() => _following = next);
    try {
      await ref.read(repositoryProvider).setFollow(ch.id, next);
      ref.read(eventsProvider).log(next ? 'follow' : 'unfollow', channelId: ch.id, videoId: widget.videoId);
    } catch (_) {
      if (!mounted) return;
      setState(() => _following = !next);
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text("Couldn't update. Check your connection.")));
    }
  }

  Future<void> _pickSpeed() async {
    const rates = [0.5, 0.75, 1.0, 1.25];
    final r = await showModalBottomSheet<double>(
      context: context,
      isScrollControlled: true, // size to content: every speed fits above the home bar
      useSafeArea: true,
      builder: (ctx) => _SheetFrame(
        title: 'Playback speed',
        // Own Material so the rows' ink shows over the sheet's decoration.
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final r in rates)
                ListTile(
                  title: Text(
                    r == 1.0 ? 'Normal (1x)' : '${_fmtRate(r)}x',
                    style: const TextStyle(color: StColors.text, fontWeight: FontWeight.w600),
                  ),
                  trailing: s.rate == r ? const Icon(Icons.check_rounded, color: StColors.green) : null,
                  onTap: () => Navigator.pop(ctx, r),
                ),
            ],
          ),
        ),
      ),
    );
    if (r == null) return;
    await s.setRate(r);
    final p = ref.read(playerPrefsProvider);
    await ref.read(playerPrefsProvider.notifier).update(p.copyWith(rate: r));
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(playerPrefsProvider);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: YoutubePlayerScaffoldLite(
        session: s,
        onWord: (word, line, ctx) => _openWord(word, line, ctx, true),
        builder: (context, player) => Scaffold(
          backgroundColor: StColors.black,
          body: SafeArea(
            bottom: false,
            child: ListenableBuilder(
              listenable: s,
              builder: (context, _) {
                if (s.loadError != null && s.detail == null) {
                  return Column(
                    children: [
                      Align(
                        alignment: Alignment.centerLeft,
                        child: _BackButton(onTap: () => context.canPop() ? context.pop() : context.go('/home')),
                      ),
                      Expanded(
                        child: MessageView(
                          icon: Icons.error_outline_rounded,
                          title: "This video can't be played",
                          body: 'It may have been removed, or you are offline.',
                          action: 'Try again',
                          onAction: s.retry,
                        ),
                      ),
                    ],
                  );
                }
                // A tablet held sideways: a full-width 16:9 video would leave no room
                // for subtitles and controls, so the column is kept about as wide as
                // the screen is tall.
                final size = MediaQuery.sizeOf(context);
                if (!kIsWeb && !s.pseudoFullscreen && size.width > size.height && size.shortestSide >= 600) {
                  return Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: size.height),
                      child: _portrait(context, player, prefs),
                    ),
                  );
                }
                return _portrait(context, player, prefs);
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _portrait(BuildContext context, Widget player, PlayerPrefs prefs) {
    final cue = s.cue;
    final d = s.detail;
    final level = ref.watch(profileProvider.select((p) => p.level));
    // Web fullscreen is laid out here (see PlayerSession.pseudoFullscreen). The player
    // keeps the same place in the tree either way, so the iframe is never reloaded.
    final size = MediaQuery.sizeOf(context);
    // A phone held sideways in a browser: the regular page would crop the video and
    // hide the subtitles, so it gets the fullscreen layout (no browser fullscreen).
    s.webLandscape = kIsWeb && size.width > size.height && size.height < 560;
    final fs = s.webFullscreen;
    final nativeRefused = !kIsWeb && s.playerError != null;
    return PopScope(
      canPop: !s.pseudoFullscreen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) s.exitFullscreen();
      },
      child: Column(
        children: [
          SizedBox(
            height: fs ? MediaQuery.sizeOf(context).height - MediaQuery.paddingOf(context).top : null,
            child: Stack(
              children: [
                // Natively, once YouTube refuses the video the plugin keeps its own
                // loading cover over our controls (state -1) and swallows taps: the
                // player is swapped for the thumbnail, with the screen's back button.
                Center(child: nativeRefused ? _RefusedVideo(session: s) : player),
                // Natively the player is drawn in an overlay above this screen, so
                // its back button lives in the player's overlay (_PlayerOverlay).
                if (!fs && (kIsWeb || nativeRefused))
                  Positioned(
                    left: 8,
                    top: 8,
                    child: _BackButton(onTap: () => context.canPop() ? context.pop() : context.go('/home')),
                  ),
                // Portrait web fullscreen: iPhone browsers can't rotate or go fullscreen
                // for a page, so the video stays full-width, subtitles sit below it and
                // turning the phone sideways switches to the landscape layout.
                if (fs && !_landscape(context)) ...[
                  Positioned(
                    left: 24,
                    right: 24,
                    top: 24,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.screen_rotation_rounded, color: StColors.muted, size: 18),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            'Turn your device sideways for a bigger picture',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: StColors.muted, fontSize: 13),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (cue != null && !s.adShowing)
                    Positioned(
                      left: 16,
                      right: 16,
                      bottom: 48 + MediaQuery.paddingOf(context).bottom,
                      child: BilingualLine(
                        en: cue.en,
                        tr: cue.tr,
                        showEn: prefs.showEn,
                        showTr: prefs.showNative,
                        onWord: _openWord,
                        highlight: _lookupWord,
                        scale: 1.1 * prefs.subSize,
                      ),
                    ),
                ],
              ],
            ),
          ),
          if (!fs) ..._below(context, prefs, cue, d, level),
        ],
      ),
    );
  }

  bool _landscape(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return size.width > size.height;
  }

  List<Widget> _below(BuildContext context, PlayerPrefs prefs, Cue? cue, VideoDetail? d, double level) {
    return [
      // Subtitle band below the video (portrait): EN on top, native below.
      Container(
        constraints: const BoxConstraints(minHeight: 100), // fits 2 EN + 2 native lines: no layout jump
        width: double.infinity,
        color: StColors.black,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        alignment: Alignment.center,
        child: s.adShowing
            ? const Text(
                'Ad. Your video continues after it.',
                textAlign: TextAlign.center,
                style: TextStyle(color: StColors.muted, fontSize: 13),
              )
            : s.playerStuck
            ? TextButton(
                onPressed: s.reloadPlayer,
                child: const Text(
                  "The video didn't load. Tap to try again.",
                  textAlign: TextAlign.center,
                  style: TextStyle(color: StColors.text, fontSize: 13),
                ),
              )
            : s.playerError != null
            ? const Text(
                "YouTube can't play this video right now. Try another one.",
                textAlign: TextAlign.center,
                style: TextStyle(color: StColors.muted, fontSize: 13),
              )
            : s.subtitlesMissing
            ? const Text(
                'Subtitles for this video are being prepared.',
                style: TextStyle(color: StColors.muted, fontSize: 13),
              )
            : cue == null
            ? const SizedBox.shrink()
            : BilingualLine(
                en: cue.en,
                tr: cue.tr,
                showEn: prefs.showEn,
                showTr: prefs.showNative,
                onWord: _openWord,
                highlight: _lookupWord,
                scale: prefs.subSize,
              ),
      ),
      _AdDisabled(
        ad: s.adShowing,
        child: _ProgressBar(session: s),
      ),
      Expanded(
        child: ColoredBox(
          color: context.pal.bg,
          child: CustomScrollView(
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                sliver: SliverToBoxAdapter(
                  child: d == null
                      ? const SizedBox(height: 80)
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              d.card.title,
                              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, height: 1.35),
                            ),
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                ChannelAvatar(channel: d.card.channel, size: 32),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        d.card.channel.title,
                                        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                                      ),
                                      ValueListenableBuilder<double>(
                                        valueListenable: s.positionListenable,
                                        builder: (context, pos, _) => Text(
                                          '${formatDuration(pos)} / ${formatDuration(s.duration > 0 ? s.duration : d.card.durationSec)} · ${cefrOf(d.card.level)} · ${fitLabel(d.card.level, level)} for you',
                                          style: TextStyle(fontSize: 12, color: context.pal.muted),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                _FollowButton(following: _following, onTap: _toggleFollow),
                              ],
                            ),
                          ],
                        ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                sliver: SliverToBoxAdapter(
                  child: _AdDisabled(
                    ad: s.adShowing,
                    child: _ControlsRow(session: s, prefs: prefs, onSpeed: _pickSpeed),
                  ),
                ),
              ),
              if (_transcriptOpen)
                SliverFillRemaining(
                  hasScrollBody: true,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: TranscriptPanel(
                      session: s,
                      prefs: prefs,
                      onClose: () => setState(() => _transcriptOpen = false),
                      onWord: _openWord,
                    ),
                  ),
                )
              else ...[
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  sliver: SliverToBoxAdapter(
                    child: _TranscriptBar(
                      count: s.cues.length,
                      nativeLang: ref.watch(profileProvider).nativeLang,
                      onTap: () => setState(() => _transcriptOpen = true),
                    ),
                  ),
                ),
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(16, 14, 16, 24 + MediaQuery.paddingOf(context).bottom),
                  sliver: SliverToBoxAdapter(child: _UpNext(related: _related)),
                ),
              ],
            ],
          ),
        ),
      ),
    ];
  }
}

String _fmtRate(double r) => r == r.roundToDouble() ? r.toStringAsFixed(0) : r.toString();

/// Hosts the YouTube player once and hands it to the layout; the overlay (gestures,
/// fullscreen subtitles and controls) is drawn by the player's controlsBuilder so it
/// follows the player into fullscreen.
class YoutubePlayerScaffoldLite extends ConsumerWidget {
  const YoutubePlayerScaffoldLite({super.key, required this.session, required this.builder, required this.onWord});
  final PlayerSession session;
  final void Function(String word, String line, BuildContext context) onWord;
  final Widget Function(BuildContext context, Widget player) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final player = YoutubePlayer(
      controller: session.controller,
      aspectRatio: 16 / 9,
      backgroundColor: StColors.black,
      enableFullScreenOnVerticalDrag: false,
      // Turning a phone sideways goes fullscreen; a tablet held in landscape is a
      // normal way to watch, so it keeps the regular layout until the button.
      autoFullScreen: MediaQuery.sizeOf(context).shortestSide < 600,
      controlsBuilder: (ctx, isFullscreen) =>
          _PlayerOverlay(session: session, fullscreen: isFullscreen, onWord: onWord),
    );
    return builder(context, player);
  }
}

class _PlayerOverlay extends ConsumerStatefulWidget {
  const _PlayerOverlay({required this.session, required this.fullscreen, required this.onWord});
  final PlayerSession session;
  final bool fullscreen;
  final void Function(String word, String line, BuildContext context) onWord;

  @override
  ConsumerState<_PlayerOverlay> createState() => _PlayerOverlayState();
}

class _PlayerOverlayState extends ConsumerState<_PlayerOverlay> {
  bool _controls = true;
  Timer? _hide;
  String? _flash; // "+5s" / "-5s" feedback

  PlayerSession get s => widget.session;

  @override
  void initState() {
    super.initState();
    _wasPlaying = s.playing;
    s.addListener(_onSession);
    _scheduleHide();
  }

  bool _wasPlaying = false;

  // Controls fade out a few seconds after playback (re)starts, however it started.
  void _onSession() {
    if (s.playing != _wasPlaying) {
      _wasPlaying = s.playing;
      if (s.playing) _scheduleHide();
    }
  }

  void _scheduleHide() {
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 4), () {
      if (mounted && s.playing) setState(() => _controls = false);
    });
  }

  @override
  void dispose() {
    s.removeListener(_onSession);
    _hide?.cancel();
    super.dispose();
  }

  void _leave() => context.canPop() ? context.pop() : context.go('/home');

  void _tap() {
    setState(() => _controls = !_controls);
    if (_controls) _scheduleHide();
  }

  void _doubleTap(TapDownDetails d, double width) {
    final forward = d.localPosition.dx > width / 2;
    HapticFeedback.selectionClick();
    s.seekBy(forward ? 5 : -5);
    setState(() => _flash = forward ? '+5s' : '-5s');
    Timer(const Duration(milliseconds: 600), () {
      if (mounted) setState(() => _flash = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(playerPrefsProvider);
    return LayoutBuilder(
      builder: (context, c) {
        TapDownDetails? last;
        return ListenableBuilder(
          listenable: s,
          builder: (context, _) {
            // Buffering (a loop or sentence seek) is not a pause: it never brings the controls up.
            final showControls = _controls || (!s.playing && s.playerState != PlayerState.buffering);
            // Web fullscreen uses the landscape layout only when the screen is landscape;
            // in portrait the screen draws subtitles below the video (see _portrait).
            final size = MediaQuery.sizeOf(context);
            final fullscreen = widget.fullscreen || (s.webFullscreen && size.width > size.height);
            // During an ad YouTube's own UI (Skip, "Visit advertiser") must take taps:
            // no mask, no gesture layer, no tap interceptor over the video.
            // Fullscreen hides the screen's own back button, so the overlay has one.
            if (s.adShowing && s.playerState != PlayerState.cued && s.playerState != PlayerState.unStarted) {
              final inFullscreen = fullscreen || s.pseudoFullscreen;
              return _AdOverlay(showBack: inFullscreen || !kIsWeb, onBack: inFullscreen ? s.exitFullscreen : _leave);
            }
            return PointerInterceptor(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _tap,
                onDoubleTapDown: (d) => last = d,
                onDoubleTap: () {
                  if (last != null) _doubleTap(last!, c.maxWidth);
                },
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _YoutubeChromeMask(session: s),
                    if (fullscreen && s.cue != null)
                      Positioned(
                        left: c.maxWidth * 0.1,
                        right: c.maxWidth * 0.1,
                        bottom: showControls ? 58 : 20,
                        child: Center(
                          child: BilingualLine(
                            en: s.cue!.en,
                            tr: s.cue!.tr,
                            showEn: prefs.showEn,
                            showTr: prefs.showNative,
                            overlay: true,
                            scale: 1.05 * prefs.subSize,
                            onWord: (w, line) => widget.onWord(w, line, context),
                          ),
                        ),
                      ),
                    // Controls sit above the subtitles so a subtitle line never hides a button.
                    AnimatedOpacity(
                      opacity: showControls ? 1 : 0,
                      duration: const Duration(milliseconds: 200),
                      child: IgnorePointer(
                        ignoring: !showControls,
                        // Any press on the controls keeps them up for another few seconds.
                        child: Listener(
                          onPointerDown: (_) => _scheduleHide(),
                          child: fullscreen ? _fullscreenControls(prefs) : _portraitControls(),
                        ),
                      ),
                    ),
                    // Natively the screen's back button is under the player (see
                    // _portrait); this one stays visible with or without controls.
                    if (!kIsWeb && !fullscreen) Positioned(left: 8, top: 8, child: _BackButton(onTap: _leave)),
                    if (_flash != null)
                      Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.6),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            _flash!,
                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _portraitControls() => Stack(
    children: [
      Positioned(
        right: 8,
        top: 8,
        child: s.pseudoFullscreen
            ? _RoundIcon(icon: Icons.fullscreen_exit_rounded, label: 'Exit fullscreen', onTap: s.exitFullscreen)
            : _RoundIcon(icon: Icons.fullscreen_rounded, label: 'Fullscreen', onTap: s.enterFullscreen),
      ),
      Center(
        child: _PlayPause(session: s, size: s.playing ? 56 : _pausedPlaySize),
      ),
    ],
  );

  Widget _fullscreenControls(PlayerPrefs prefs) {
    final title = s.detail?.card.title ?? '';
    // Safe area: a notched iPhone held sideways keeps the buttons clear of the notch.
    final inset = MediaQuery.paddingOf(context);
    return Stack(
      children: [
        // The scrim only dims; taps go through it to the subtitle words below.
        const Positioned.fill(
          child: IgnorePointer(child: ColoredBox(color: Color(0x40000000))),
        ),
        Positioned(
          left: 44 + inset.left,
          right: 44 + inset.right,
          top: 14 + inset.top,
          child: Row(
            children: [
              // A phone that is simply held sideways has no fullscreen to leave: Back.
              if (s.webLandscape && !s.pseudoFullscreen)
                _RoundIcon(icon: Icons.arrow_back_ios_new_rounded, label: 'Back', onTap: _leave)
              else
                _RoundIcon(icon: Icons.fullscreen_exit_rounded, label: 'Exit fullscreen', onTap: s.exitFullscreen),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600),
                ),
              ),
              _SubToggle(
                label: 'EN',
                on: prefs.showEn,
                onTap: () => ref.read(playerPrefsProvider.notifier).update(prefs.copyWith(showEn: !prefs.showEn)),
              ),
              const SizedBox(width: 8),
              _SubToggle(
                label: 'VI',
                on: prefs.showNative,
                onTap: () =>
                    ref.read(playerPrefsProvider.notifier).update(prefs.copyWith(showNative: !prefs.showNative)),
              ),
            ],
          ),
        ),
        Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _RoundIcon(
                icon: Icons.skip_previous_rounded,
                label: 'Previous sentence',
                onTap: s.previousSentence,
                size: 52,
              ),
              const SizedBox(width: 64),
              _PlayPause(session: s, size: s.playing ? 64 : _pausedPlaySize),
              const SizedBox(width: 64),
              _RoundIcon(icon: Icons.skip_next_rounded, label: 'Next sentence', onTap: s.nextSentence, size: 52),
            ],
          ),
        ),
        Positioned(
          left: 56 + inset.left,
          right: 56 + inset.right,
          bottom: 4 + inset.bottom,
          child: Row(
            children: [
              ValueListenableBuilder<double>(
                valueListenable: s.positionListenable,
                builder: (context, pos, _) => Text(
                  formatDuration(pos),
                  style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
              Expanded(child: _ProgressBar(session: s, dark: true)),
              Text(
                formatDuration(s.duration),
                style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Our play button while paused: as big as YouTube's own centre button (0.18 of a
/// 402 pt wide box = 72 pt) and nearly opaque, so YouTube's never shows around it.
const _pausedPlaySize = 72.0;

class _PlayPause extends StatelessWidget {
  const _PlayPause({required this.session, required this.size});
  final PlayerSession session;
  final double size;

  @override
  Widget build(BuildContext context) => _RoundIcon(
    icon: session.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
    label: session.playing ? 'Pause' : 'Play',
    onTap: session.togglePlay,
    size: size,
    opacity: session.playing ? 0.5 : 0.8,
  );
}

class _RoundIcon extends StatelessWidget {
  const _RoundIcon({required this.icon, required this.label, required this.onTap, this.size = 44, this.opacity = 0.5});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final double size;

  /// Opacity of the black disc behind the icon.
  final double opacity;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    child: Material(
      color: Colors.black.withValues(alpha: opacity),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: SizedBox(
          width: size,
          height: size,
          child: Icon(icon, color: Colors.white, size: size * 0.55),
        ),
      ),
    ),
  );
}

class _BackButton extends StatelessWidget {
  const _BackButton({required this.onTap});
  final VoidCallback onTap;
  @override
  // On the web the YouTube iframe would swallow clicks over it: PointerInterceptor
  // (a no-op on mobile) keeps widgets drawn over the video clickable.
  Widget build(BuildContext context) => PointerInterceptor(
    child: _RoundIcon(icon: Icons.arrow_back_ios_new_rounded, label: 'Back', onTap: onTap),
  );
}

class _SubToggle extends StatelessWidget {
  const _SubToggle({required this.label, required this.on, required this.onTap});
  final String label;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    toggled: on,
    label: '$label subtitles',
    child: GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      // 34 pt chip inside a 44 pt tap area.
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Container(
          height: 34,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? const Color(0xD90E2416) : Colors.black.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: on ? StColors.green : StColors.border),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w800,
              color: on ? StColors.green : StColors.muted,
              decoration: on ? null : TextDecoration.lineThrough,
            ),
          ),
        ),
      ),
    ),
  );
}

class _ProgressBar extends StatefulWidget {
  const _ProgressBar({required this.session, this.dark = false});
  final PlayerSession session;
  final bool dark;

  @override
  State<_ProgressBar> createState() => _ProgressBarState();
}

class _ProgressBarState extends State<_ProgressBar> {
  double? _drag;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<double>(
      valueListenable: widget.session.positionListenable,
      builder: (context, pos, _) => _bar(pos),
    );
  }

  Widget _bar(double pos) {
    final s = widget.session;
    final dur = s.duration > 0 ? s.duration : 1.0;
    final v = (_drag ?? pos / dur).clamp(0.0, 1.0);
    // Taller than it looks: the whole box takes drags (a thin bar is hard to hit).
    return SizedBox(
      height: widget.dark ? 32 : 24,
      child: SliderTheme(
        data: SliderThemeData(
          trackHeight: 3,
          activeTrackColor: StColors.green,
          inactiveTrackColor: widget.dark ? Colors.white.withValues(alpha: 0.3) : const Color(0xFF4A4A4A),
          thumbColor: StColors.green,
          overlayShape: SliderComponentShape.noOverlay,
          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
          trackShape: const RectangularSliderTrackShape(),
        ),
        child: Slider(
          value: v,
          semanticFormatterCallback: (x) => formatDuration(x * dur),
          onChanged: (x) => setState(() => _drag = x),
          onChangeEnd: (x) {
            setState(() => _drag = null);
            s.seekTo(x * dur);
          },
        ),
      ),
    );
  }
}

class _FollowButton extends StatelessWidget {
  const _FollowButton({required this.following, required this.onTap});
  final bool following;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return SizedBox(
      height: 34,
      child: FilledButton.icon(
        onPressed: onTap,
        icon: following ? const Icon(Icons.check_rounded, size: 16) : const SizedBox.shrink(),
        label: Text(following ? 'Following' : 'Follow'),
        style: FilledButton.styleFrom(
          backgroundColor: following ? p.raised : p.text,
          foregroundColor: following ? p.text : p.bg,
          padding: EdgeInsets.only(left: following ? 10 : 14, right: 14),
          textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, fontFamily: 'Inter'),
          shape: const StadiumBorder(),
        ),
      ),
    );
  }
}

class _ControlsRow extends ConsumerWidget {
  const _ControlsRow({required this.session, required this.prefs, required this.onSpeed});
  final PlayerSession session;
  final PlayerPrefs prefs;
  final VoidCallback onSpeed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = session;
    final n = ref.read(playerPrefsProvider.notifier);
    return Row(
      children: [
        _Chip(icon: Icons.skip_previous_rounded, label: 'Previous sentence', onTap: s.previousSentence, square: true),
        const SizedBox(width: 5),
        _Chip(text: '${_fmtRate(s.rate)}x', label: 'Playback speed', onTap: onSpeed),
        const SizedBox(width: 5),
        _Chip(
          text: 'EN',
          label: 'English subtitles',
          toggle: true,
          on: prefs.showEn,
          strikeWhenOff: true,
          onTap: () => n.update(prefs.copyWith(showEn: !prefs.showEn)),
        ),
        const SizedBox(width: 5),
        _Chip(
          text: 'VI',
          label: 'Vietnamese subtitles',
          toggle: true,
          on: prefs.showNative,
          strikeWhenOff: true,
          onTap: () => n.update(prefs.copyWith(showNative: !prefs.showNative)),
        ),
        const SizedBox(width: 5),
        _Chip(
          icon: Icons.repeat_one_rounded,
          label: 'Loop this sentence',
          toggle: true,
          on: s.rules.loop,
          square: true,
          onTap: () => s.setLoop(!s.rules.loop),
        ),
        const SizedBox(width: 5),
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: _Chip(
              icon: Icons.pause_circle_outline_rounded,
              text: 'Auto-pause',
              label: 'Auto-pause after each sentence',
              toggle: true,
              on: s.rules.autoPause,
              onTap: () {
                s.setAutoPause(!s.rules.autoPause);
                n.update(prefs.copyWith(autoPause: s.rules.autoPause));
              },
            ),
          ),
        ),
        const SizedBox(width: 5),
        _Chip(icon: Icons.skip_next_rounded, label: 'Next sentence', onTap: s.nextSentence, square: true),
      ],
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({
    this.icon,
    this.text,
    required this.label,
    required this.onTap,
    this.toggle = false,
    this.on = false,
    this.square = false,
    this.strikeWhenOff = false,
  });
  final IconData? icon;
  final String? text;
  final String label;
  final VoidCallback onTap;
  final bool toggle, on, square, strikeWhenOff;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final active = toggle && on;
    final fg = active ? StColors.green : (toggle && strikeWhenOff ? p.muted : p.text);
    return Semantics(
      button: true,
      toggled: toggle ? on : null,
      label: label,
      excludeSemantics: true,
      child: Material(
        color: active ? StColors.greenDeep : p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: active ? StColors.green : p.border),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          child: SizedBox(
            height: 36,
            width: square ? 36 : null,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: square ? 0 : 9),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (icon != null) Icon(icon, size: 18, color: fg),
                  if (icon != null && text != null) const SizedBox(width: 5),
                  if (text != null)
                    Flexible(
                      // Narrow phones (375 pt): shrink the label a little instead of clipping it.
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          text!,
                          maxLines: 1,
                          softWrap: false,
                          style: TextStyle(
                            fontSize: icon != null ? 12 : 13,
                            fontWeight: icon != null ? FontWeight.w700 : FontWeight.w800,
                            color: fg,
                            decoration: toggle && strikeWhenOff && !on ? TextDecoration.lineThrough : null,
                          ),
                        ),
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
}

class _TranscriptBar extends StatelessWidget {
  const _TranscriptBar({required this.count, required this.nativeLang, required this.onTap});
  final int count;
  final String nativeLang;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Material(
      color: p.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: p.border),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: SizedBox(
          height: 48,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              children: [
                const Icon(Icons.subject_rounded, size: 20),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text('Transcript', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                ),
                Text('EN + ${nativeLang.toUpperCase()} · $count lines', style: TextStyle(fontSize: 12, color: p.muted)),
                const SizedBox(width: 6),
                Icon(Icons.expand_more_rounded, color: p.muted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _UpNext extends StatelessWidget {
  const _UpNext({required this.related});
  final Future<List<VideoCard>> related;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return FutureBuilder<List<VideoCard>>(
      future: related,
      builder: (context, snap) {
        final items = snap.data ?? const [];
        if (items.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'UP NEXT',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 0.5, color: p.muted),
            ),
            const SizedBox(height: 12),
            for (final v in items)
              Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => context.pushReplacement('/watch/${v.id}'),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(width: 128, child: VideoThumb(video: v, radius: 10, small: true)),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              v.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, height: 1.35),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              [v.channel.title, formatDuration(v.durationSec)].join(' · '),
                              style: TextStyle(fontSize: 12, color: p.muted),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _SheetFrame extends StatelessWidget {
  const _SheetFrame({required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    decoration: const BoxDecoration(
      color: StColors.sheet,
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    padding: EdgeInsets.fromLTRB(8, 12, 8, 12 + MediaQuery.paddingOf(context).bottom),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Text(
            title,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: StColors.text),
          ),
        ),
        child,
      ],
    ),
  );
}

/// Hides YouTube's own UI (title bar with avatar, "More videos" row, logo, cued and
/// end screens) that the embedded player draws even with controls off: our title,
/// channel and up-next list are already on the page (Quoc, 2026-12-18). Which parts
/// are covered in which state is decided by [chromeMaskFor] (unit-tested); band
/// sizes come from [ChromeBands]. Bands appear at once (a fade-in would let
/// YouTube's UI show through) and have a short soft edge on the picture side. The
/// mask never takes input (IgnorePointer). A WebKit iPhone test guards this before
/// every deploy (deploy/web-preview/e2e).
class _YoutubeChromeMask extends StatelessWidget {
  const _YoutubeChromeMask({required this.session});
  final PlayerSession session;

  @override
  Widget build(BuildContext context) {
    final s = session;
    final mask = chromeMaskFor(
      state: s.playerState,
      started: s.started,
      recentlySeeked: s.recentlySeeked,
      firstStartTop: s.firstStartTop,
      ad: s.adShowing,
    );
    if (mask.isNone) return const SizedBox.shrink();
    if (mask.thumbnail) {
      return IgnorePointer(
        child: ColoredBox(
          color: Colors.black,
          child: ThumbImage(videoId: s.videoId, url: s.detail?.card.thumbnailUrl ?? ''),
        ),
      );
    }
    return IgnorePointer(
      child: LayoutBuilder(
        builder: (context, c) {
          final h = c.maxHeight;
          return Stack(
            children: [
              // Paused: the frame stays visible for context, dimmed under our play button.
              if (mask.dim) Positioned.fill(child: ColoredBox(color: Colors.black.withValues(alpha: 0.45))),
              if (mask.top)
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  height: ChromeBands.top(h) + ChromeBands.fade,
                  child: _Band(solid: ChromeBands.top(h), fromTop: true),
                ),
              if (mask.bottom)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: ChromeBands.bottom(h) + ChromeBands.fade,
                  child: _Band(solid: ChromeBands.bottom(h), fromTop: false),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// A black band, opaque for [solid] logical pixels from the box edge, then fading
/// to nothing over [ChromeBands.fade] towards the middle of the picture.
class _Band extends StatelessWidget {
  const _Band({required this.solid, required this.fromTop});
  final double solid;
  final bool fromTop;

  @override
  Widget build(BuildContext context) {
    final stop = solid / (solid + ChromeBands.fade);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: fromTop ? Alignment.topCenter : Alignment.bottomCenter,
          end: fromTop ? Alignment.bottomCenter : Alignment.topCenter,
          colors: [Colors.black, Colors.black, Colors.black.withValues(alpha: 0)],
          stops: [0, stop, 1],
        ),
      ),
    );
  }
}

/// Greys out and disables controls that would act on the ad's timeline.
class _AdDisabled extends StatelessWidget {
  const _AdDisabled({required this.ad, required this.child});
  final bool ad;
  final Widget child;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    ignoring: ad,
    child: Opacity(opacity: ad ? 0.35 : 1, child: child),
  );
}

/// What the player shows over an ad: only a back button (fullscreen; in portrait
/// the screen's own back button stays) and a small "Ad" label at the top centre,
/// away from YouTube's Skip button (bottom right) and its advertiser links. Nothing
/// else catches taps, so YouTube's ad UI works.
class _AdOverlay extends StatelessWidget {
  const _AdOverlay({required this.showBack, required this.onBack});
  final bool showBack;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      if (showBack)
        Positioned(
          left: 16,
          top: 12,
          child: PointerInterceptor(
            child: _RoundIcon(icon: Icons.arrow_back_ios_new_rounded, label: 'Back', onTap: onBack, size: 40),
          ),
        ),
      Positioned(
        top: 10,
        left: 0,
        right: 0,
        child: IgnorePointer(
          child: Center(
            child: Semantics(
              label: 'Ad playing. Your video continues after it.',
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: const Text(
                  'Ad',
                  style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
                ),
              ),
            ),
          ),
        ),
      ),
    ],
  );
}

/// The video's thumbnail in place of a player YouTube refused (native only).
class _RefusedVideo extends StatelessWidget {
  const _RefusedVideo({required this.session});
  final PlayerSession session;

  @override
  Widget build(BuildContext context) => AspectRatio(
    aspectRatio: 16 / 9,
    child: ColoredBox(
      color: Colors.black,
      child: Opacity(
        opacity: 0.5,
        child: ThumbImage(videoId: session.videoId, url: session.detail?.card.thumbnailUrl ?? ''),
      ),
    ),
  );
}
