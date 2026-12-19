import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../../core/app_frame.dart';
import '../../core/connectivity.dart'; // wave 3
import '../../core/events.dart';
import '../../core/orientation.dart';
import '../../core/platform/back_trap.dart';
import '../../core/platform/browser_bar.dart';
import '../../core/providers.dart';
import '../../data/repository.dart' show NotFoundException;
import '../../models/community_models.dart' show UnavailableReason;
import '../../models/level.dart';
import '../../models/models.dart';
import '../../theme/app_theme.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../home/feed_controller.dart';
import '../translate/word_sheet.dart';
import 'chrome_mask.dart';
import 'hidden_controls.dart';
import 'player_session.dart';
import 'subtitle_band.dart';
import 'transcript.dart';
import 'video_unavailable.dart'; // wave 3
import '../../widgets/sheet_or_panel.dart';
import '../../widgets/speed_choices.dart';
import '../../widgets/sheets.dart';
import '../../widgets/tap_target.dart';
import '../../widgets/nav.dart';

/// The browser side of the web fullscreen; null in the native apps (tests fake it).
final webFullscreenProvider = Provider<WebFullscreen?>((_) => kIsWeb ? const WebFullscreen() : null);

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
      webFullscreen: ref.read(webFullscreenProvider),
    )..setAutoPause(prefs.autoPause);
    s.addListener(_onSession);
    // Review #6: the app is portrait-only; the player's own fullscreen (native apps)
    // turns sideways and hides the system bars until it is left.
    s.controller.setFullScreenListener(_onNativeFullscreen);
    // A phone held sideways shows the video on the whole screen (QA round 5 H1),
    // like the web fullscreen, which takes the whole window too (round 5 iPad H1).
    _window = AppFrame.fullWindow.request(FullWindow.phoneLandscape);
    _related = ref.read(repositoryProvider).related(widget.videoId).catchError((_) => <VideoCard>[]);
  }

  Object? _reportedError;

  void _onSession() {
    // A load that could not reach the server tells the app it is offline, so the
    // connection is probed and the retry above fires when it is back.
    final err = s.loadError;
    if (err != null && !identical(err, _reportedError)) {
      _reportedError = err;
      ref.read(networkStatusProvider.notifier).report(err);
    }
    if (!_followKnown && s.detail != null) {
      _followKnown = true;
      setState(() => _following = s.detail!.following);
    }
    // Web fullscreen: the browser's Back leaves fullscreen, not the video (review #7).
    if (s.pseudoFullscreen != _webFullscreen) {
      _webFullscreen = s.pseudoFullscreen;
      _window.mode = _webFullscreen ? FullWindow.always : FullWindow.phoneLandscape;
      if (_webFullscreen) {
        _backTrap.arm(s.exitFullscreen);
      } else {
        _backTrap.release();
      }
    }
  }

  late final FullWindowRequest _window;

  final _backTrap = BackTrap();
  bool _webFullscreen = false;

  bool _nativeFullscreen = false;

  void _onNativeFullscreen(bool on) {
    _nativeFullscreen = on;
    unawaited(on ? AppOrientation.enterVideoFullscreen() : AppOrientation.exitVideoFullscreen());
  }

  @override
  void dispose() {
    if (_nativeFullscreen) unawaited(AppOrientation.exitVideoFullscreen());
    _room.dispose();
    _backTrap.dispose();
    _window.release();
    s.removeListener(_onSession);
    s.dispose();
    // Progress changed: refresh the continue bar and the feeds' progress lines.
    final container = _container;
    Future.microtask(() => container.invalidate(continueProvider));
    super.dispose();
  }

  /// Opens the word sheet. In fullscreen ([sheetContext] is the fullscreen overlay)
  /// it slides in as a side panel over the paused video, as designed. A word from
  /// the subtitle band ([fromBand]) keeps its line in view on a tablet: the sheet
  /// only takes the room below the band (QA round 5 iPad H3).
  Future<void> _openWord(
    String word,
    String line, {
    BuildContext? sheetContext,
    bool fullscreen = false,
    int? cueIndex,
    int? wordIndex,
    bool fromBand = false,
  }) async {
    HapticFeedback.selectionClick();
    final idx = cueIndex ?? s.index; // the tapped line (transcript) or the playing one
    final at = idx >= 0 && idx < s.cues.length ? s.cues[idx].start : s.position;
    setState(() => _lookupWord = word);
    await s.beginLookup();
    if (!mounted) return;
    var replayed = false;
    final resumes = s.resumesAfterLookup;
    Widget wordSheet(BuildContext _) => WordSheet(
      word: word,
      resumesVideo: resumes,
      sentence: line,
      wordIndex: wordIndex,
      videoId: widget.videoId,
      at: at,
      cue: idx >= 0 && idx < s.cues.length ? s.cues[idx] : null,
      video: s.detail?.card,
      onReplay: () {
        replayed = true;
        s.replaySentence(idx);
      },
    );
    final ctx = sheetContext ?? context;
    if (!ctx.mounted) return;
    // One route for the whole lookup: a side panel while the landscape layout is
    // up (subtitles over the picture), a bottom sheet otherwise, chosen again on a
    // rotation (QA round 6 iPhone M1, iPad M1). On a tablet the bottom sheet stays
    // under the subtitle line, measured again after a rotation.
    await showSheetOrPanel<void>(
      context: ctx,
      builder: wordSheet,
      panel: _panelLayout,
      refresh: Listenable.merge([s, AppOrientation.videoFullscreen]),
      panelWidth: wordPanelWidth,
      // The fullscreen player is always dark, so is its word panel.
      panelTheme: buildTheme(Brightness.dark),
      room: fromBand || fullscreen ? _room : null,
    );
    if (!mounted) return;
    setState(() => _lookupWord = null);
    if (!replayed) await s.endLookup();
  }

  final _bandKey = GlobalKey(debugLabel: 'subtitle-band');

  /// The height under the subtitle band, on a tablet; null on a phone, whose word
  /// sheet is designed to grow over the paused video when it needs to. Measured
  /// after every layout, so an open sheet follows a rotation.
  final _room = ValueNotifier<double?>(null);

  void _measureRoom() {
    if (!mounted) return;
    _room.value = _roomBelowBand();
  }

  /// Whether a word sheet opened now is the side panel: the landscape layout
  /// (native fullscreen, web fullscreen or a phone sideways, held landscape).
  /// The transcript as a side panel over a sideways phone's picture. Turned
  /// upright, the panel closes and the page's own transcript opens instead.
  bool _transcriptPanel = false;

  /// The transcript panel is closing because the phone was turned upright: the
  /// page's transcript takes over, so the transcript stays open.
  bool _panelTurnedUpright = false;

  Future<void> _openTranscriptPanel() async {
    if (_transcriptPanel) return;
    _panelTurnedUpright = false;
    setState(() => _transcriptPanel = true);
    await showSheetOrPanel<void>(
      context: context,
      panel: (_) => true,
      panelWidth: wordPanelWidth,
      panelTheme: buildTheme(Brightness.dark),
      builder: (c) => SizedBox(
        key: const ValueKey('transcript-panel'),
        height: MediaQuery.sizeOf(c).height,
        child: SafeArea(
          left: false,
          child: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Consumer(
              builder: (c, ref, _) => TranscriptPanel(
                session: s,
                prefs: ref.watch(playerPrefsProvider),
                onClose: () => Navigator.of(c).pop(),
                onWord: (word, line, cue) => _openWord(word, line, cueIndex: cue, sheetContext: c, fullscreen: true),
              ),
            ),
          ),
        ),
      ),
    );
    if (!mounted) return;
    setState(() {
      _transcriptPanel = false;
      // One open / closed state for both layouts: closed by the learner, it is
      // closed upright too; turned upright, the page's transcript is open.
      _transcriptOpen = _panelTurnedUpright;
      _panelTurnedUpright = false;
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Turned upright with the transcript panel open: the page shows it under the video.
    if (_transcriptPanel && !_panelLayout(context)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_transcriptPanel) return;
        _panelTurnedUpright = true;
        Navigator.of(context, rootNavigator: true).popUntil((r) => r is! PopupRoute);
        setState(() => _transcriptOpen = true);
      });
    }
    // Turned sideways with the page's transcript open: the panel opens, so a round
    // trip keeps the transcript open (QA round 7 Android L3).
    if (_transcriptOpen && !_transcriptPanel && _transcriptBeside(context)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_transcriptOpen || _transcriptPanel || !_transcriptBeside(context)) return;
        // Not over a word sheet that is open (it turns into the panel itself).
        if (!(ModalRoute.of(context)?.isCurrent ?? false)) return;
        unawaited(_openTranscriptPanel());
      });
    }
    _onRouteCovered();
  }

  /// Whether the transcript is a panel beside the picture: a phone held sideways
  /// (not the web fullscreen, which has no transcript button).
  bool _transcriptBeside(BuildContext c) => FrameInfo.of(c).phoneLandscape && !s.pseudoFullscreen;

  /// Another page over the player (the notification prompt after a first Follow,
  /// QA round 7 iPhone L6): the video pauses, and plays again when it is closed.
  /// Sheets over the player handle the video themselves (a word lookup pauses it;
  /// the speed sheet lets it play), so only pages count.
  void _onRouteCovered() {
    final route = ModalRoute.of(context);
    if (route == null) return;
    final covered = !route.isCurrent && route.isActive && AppFrame.modals.top == null;
    if (covered) {
      unawaited(s.suspend());
    } else if (route.isCurrent) {
      unawaited(s.resume());
    }
  }

  bool _panelLayout(BuildContext c) {
    final size = MediaQuery.sizeOf(c);
    if (size.width <= size.height) return false;
    return AppOrientation.videoFullscreen.value || playerImmersive(c, s.pseudoFullscreen);
  }

  double? _roomBelowBand() {
    if (!FrameInfo.of(context).tablet) return null;
    final box = _bandKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return null;
    final bottom = box.localToGlobal(Offset(0, box.size.height)).dy;
    return MediaQuery.sizeOf(context).height - bottom;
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
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Couldn't update. Check your connection.")));
    }
  }

  Future<void> _pickSpeed() async {
    // On a tablet the sheet stays under the subtitle line, like the word sheet, so
    // the video keeps its subtitles while the speed changes (QA round 7 iPad M1).
    // Fullscreen has no band: the sheet is free there.
    final room = AppOrientation.videoFullscreen.value || s.pseudoFullscreen ? null : _room;
    final r = await showAppSheet<double>(
      context: context,
      builder: (ctx) {
        final sheet = _SheetFrame(
          title: 'Playback speed',
          // Own Material so the rows' ink shows over the sheet's decoration.
          child: Material(
            type: MaterialType.transparency,
            child: SpeedChoices(current: s.rate, onPick: (r) => Navigator.pop(ctx, r), textColor: ctx.pal.text, checkColor: ctx.pal.accent),
          ),
        );
        return room == null ? sheet : LiveSheetRoom(room: room, child: sheet);
      },
    );
    if (r == null) return;
    await s.setRate(r);
    final p = ref.read(playerPrefsProvider);
    await ref.read(playerPrefsProvider.notifier).update(p.copyWith(rate: r));
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(playerPrefsProvider);
    // Offline when the video failed to load: try again by itself once the network
    // is back, like Home and Clips (QA round 4 #16).
    ref.listen(networkStatusProvider.select((n) => n.online), (was, online) {
      if (was == false && online && s.loadError != null && s.detail == null) s.retry();
    });
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: withBrowserBar(SystemUiOverlayStyle.light, StColors.black),
      child: YoutubePlayerScaffoldLite(
        session: s,
        onWord: (word, line, ctx, wordIndex) => _openWord(word, line, sheetContext: ctx, fullscreen: true, wordIndex: wordIndex),
        onSpeed: _pickSpeed,
        onLeave: () => popOrGo(context, '/home'),
        onTranscript: _openTranscriptPanel,
        lookupWord: _lookupWord,
        sidePanel: _transcriptPanel,
        builder: (context, player) => Scaffold(
          backgroundColor: StColors.black,
          body: SafeArea(
            bottom: false,
            child: ListenableBuilder(
              listenable: s,
              builder: (context, _) {
                // Wave 3: removed / private / embedding-disabled videos (design VideoUnavailable).
                if (s.loadError is NotFoundException && s.detail == null) {
                  return VideoUnavailableView(videoId: widget.videoId, reason: UnavailableReason.removed, related: _related, report: false);
                }
                final unavailable = unavailableReasonFor(s.playerError);
                if (unavailable != null) return VideoUnavailableView(videoId: widget.videoId, reason: unavailable, related: _related);
                if (s.loadError != null && s.detail == null) {
                  final offline = isNetworkError(s.loadError);
                  // Drawn on the player's black page, so dark in both themes.
                  return Theme(
                    data: buildTheme(Brightness.dark),
                    child: Material(
                      type: MaterialType.transparency,
                      child: Column(
                        children: [
                          Align(
                            alignment: Alignment.centerLeft,
                            child: _BackButton(onTap: () => popOrGo(context, '/home')),
                          ),
                          Expanded(
                            child: MessageView(
                              icon: offline ? Icons.wifi_off_rounded : Icons.error_outline_rounded,
                              title: offline ? 'You’re offline' : "This video can't be played",
                              body: offline ? 'Check your connection and try again.' : 'Something went wrong. Try again in a moment.',
                              action: 'Try again',
                              onAction: s.retry,
                            ),
                          ),
                        ],
                      ),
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
    // The room under the subtitle line, for an open word sheet, once laid out.
    WidgetsBinding.instance.addPostFrameCallback((_) => _measureRoom());
    final cue = s.cue;
    final d = s.detail;
    final level = ref.watch(profileProvider.select((p) => p.level));
    // The video takes the whole screen in the web fullscreen and on a phone held
    // sideways (QA round 5 H1: the subtitles and controls under a full-width video
    // were off a sideways phone's screen). The player keeps the same place in the
    // tree either way, so the iframe is never reloaded.
    final immersive = playerImmersive(context, s.pseudoFullscreen);
    final mq = MediaQuery.of(context);
    final height = mq.size.height - mq.padding.top;
    // A wide window with the transcript open gives it the video's room too (QA round
    // 6 iPad L1: 3–4 lines were left at 1180x820).
    final video = videoHeightFor(
      mq.size.width,
      height,
      immersive: immersive,
      share: _transcriptOpen && mq.size.width > mq.size.height ? transcriptVideoShare : maxVideoShare,
    );
    final nativeRefused = !kIsWeb && s.playerError != null;
    return PopScope(
      canPop: !s.pseudoFullscreen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) s.exitFullscreen();
      },
      child: Column(
        children: [
          SizedBox(
            height: immersive ? height : video,
            child: Stack(
              children: [
                // Natively, once YouTube refuses the video the plugin keeps its own
                // loading cover over our controls (state -1) and swallows taps: the
                // player is swapped for the thumbnail, with the screen's back button.
                Center(child: nativeRefused ? _RefusedVideo(session: s) : player),
                // Natively the player is drawn in an overlay above this screen, so
                // its back button lives in the player's overlay (PlayerOverlay).
                if (!immersive && (kIsWeb || nativeRefused))
                  Positioned(left: 8, top: 8, child: _BackButton(onTap: () => popOrGo(context, '/home'))),
                // YouTube's loading cover hides our controls until the video is cued:
                // a loading sign over it, and where the page under the video is
                // hidden (a phone held sideways, the web fullscreen) the way back and
                // what went wrong (QA round 7 iPhone M1).
                if ((s.playerLoading && !nativeRefused) || (immersive && s.playerError != null))
                  Positioned.fill(
                    child: PlayerPending(
                      session: s,
                      immersive: immersive,
                      onBack: s.pseudoFullscreen ? s.exitFullscreen : () => popOrGo(context, '/home'),
                    ),
                  ),
                // Portrait web fullscreen: iPhone browsers can't rotate or go fullscreen
                // for a page, so the video stays full-width, subtitles sit just below it
                // and turning the device sideways switches to the landscape layout.
                if (immersive && !_landscape(context)) ...[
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
                            'Turn your ${FrameInfo.of(context).tablet ? 'tablet' : 'phone'} sideways for a bigger picture',
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: StColors.muted, fontSize: 13),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (cue != null && !s.adShowing)
                    Positioned(
                      left: 16,
                      right: 16,
                      // Under the video, where the eye already is (an iPad's screen
                      // bottom is far from it: QA round 5 iPad H1).
                      top: (height + video) / 2 + 20,
                      child: BilingualLine(
                        en: cue.en,
                        tr: cue.tr,
                        showEn: prefs.showEn,
                        showTr: prefs.showNative,
                        onWord: (w, line, i) => _openWord(w, line, wordIndex: i),
                        highlight: _lookupWord,
                        scale: 1.1 * prefs.subSize,
                      ),
                    ),
                ],
              ],
            ),
          ),
          if (!immersive) ..._below(context, prefs, cue, d, level),
        ],
      ),
    );
  }

  bool _landscape(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return size.width > size.height;
  }

  List<Widget> _below(BuildContext context, PlayerPrefs prefs, Cue? cue, VideoDetail? d, double level) {
    // Short phones with the transcript open: the transcript (which highlights the
    // playing line, EN + VI) takes the subtitle band's room too (QA round 4 #2).
    final bandHidden = _transcriptOpen && MediaQuery.sizeOf(context).height < 700;
    return [
      // Subtitle band below the video (portrait): EN on top, native below.
      if (!bandHidden)
      Container(
        key: _bandKey,
        constraints: const BoxConstraints(minHeight: 100), // fits 2 EN + 2 native lines: no layout jump
        width: double.infinity,
        color: StColors.black,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        alignment: Alignment.center,
        child:
            playerStatusMessage(s) ??
            (cue == null
                ? const SizedBox.shrink()
                : BilingualLine(
                    en: cue.en,
                    tr: cue.tr,
                    showEn: prefs.showEn,
                    showTr: prefs.showNative,
                    onWord: (w, line, i) => _openWord(w, line, wordIndex: i, fromBand: true),
                    highlight: _lookupWord,
                    scale: prefs.subSize,
                  )),
      ),
      _AdDisabled(ad: s.adShowing, child: _ProgressBar(session: s)),
      Expanded(
        child: ColoredBox(
          color: context.pal.bg,
          child: CustomScrollView(
            slivers: [
              // While the transcript is open it gets the room of the title and the
              // channel row, YouTube-style (QA round 4 #2: one line was left on SE).
              if (!_transcriptOpen)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                sliver: SliverToBoxAdapter(
                  child: d == null
                      ? const SizedBox(height: 80)
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(d.card.title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, height: 1.35)),
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                // The channel opens its page (review #18).
                                Expanded(
                                  child: Semantics(
                                    button: true,
                                    hint: 'Open channel',
                                    child: Material(
                                      type: MaterialType.transparency,
                                      child: InkWell(
                                        key: const ValueKey('player-channel'),
                                        borderRadius: BorderRadius.circular(10),
                                        onTap: () => context.push('/channel/${d.card.channel.id}'),
                                        // Full size to touch (QA round 7 Android L4: 41 dp).
                                        child: ConstrainedBox(
                                          constraints: BoxConstraints(minHeight: minTapTarget(context)),
                                          child: Row(
                                            children: [
                                              ChannelAvatar(channel: d.card.channel, size: 32),
                                              const SizedBox(width: 10),
                                              Expanded(
                                                child: Column(
                                                  crossAxisAlignment: CrossAxisAlignment.start,
                                                  children: [
                                                    Text(
                                                      d.card.channel.title,
                                                      maxLines: 1,
                                                      overflow: TextOverflow.ellipsis,
                                                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                                                    ),
                                                    // One line: the ticking time never rewraps the row
                                                    // (QA round 4 #2); the level text gives way first.
                                                    Row(
                                                      children: [
                                                        ValueListenableBuilder<double>(
                                                          valueListenable: s.positionListenable,
                                                          builder: (context, pos, _) => Text(
                                                            '${formatDuration(pos)} / ${formatDuration(s.duration > 0 ? s.duration : d.card.durationSec)}',
                                                            maxLines: 1,
                                                            style: TextStyle(fontSize: 12, color: context.pal.muted, fontFeatures: const [FontFeature.tabularFigures()]),
                                                          ),
                                                        ),
                                                        Flexible(
                                                          child: Text(
                                                            ' · ${cefrOf(d.card.level)} · ${fitLabel(d.card.level, level)} for you',
                                                            maxLines: 1,
                                                            overflow: TextOverflow.ellipsis,
                                                            style: TextStyle(fontSize: 12, color: context.pal.muted),
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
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
                // The chips carry half a gap each side: they still line up at 16.
                padding: EdgeInsets.fromLTRB(16 - _chipGap / 2, _transcriptOpen ? 4 : 10, 16 - _chipGap / 2, 0),
                sliver: SliverToBoxAdapter(
                  child: _AdDisabled(ad: s.adShowing, child: _ControlsRow(session: s, prefs: prefs, onSpeed: _pickSpeed)),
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
                      onWord: (word, line, cue) => _openWord(word, line, cueIndex: cue),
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

/// Whether the video takes the whole screen: the web fullscreen, and a phone held
/// sideways, where the page under a full-width video would be off screen (QA
/// round 5 H1). Native fullscreen is the player's own (see [YoutubePlayer]).
bool playerImmersive(BuildContext context, bool pseudoFullscreen) => pseudoFullscreen || FrameInfo.of(context).phoneLandscape;

/// Whether the portrait web fullscreen's top row, [row] wide, has room for the
/// sentence tools (speed, loop, auto-pause) beside Exit and the subtitle switches,
/// each a full [minTarget] to touch (the speed chip a little wider).
@visibleForTesting
bool compactFullscreenTools(double row, double minTarget) => row >= 6 * minTarget + 62;

/// Of the page's height, the most the video may take outside fullscreen, so the
/// subtitles, the controls and room for the word sheet stay in view on a short or
/// wide window (an iPad in landscape, a computer).
const maxVideoShare = 0.45;

/// The height of the video box for a page of [width] x [height]: 16:9 at the full
/// width, up to [maxVideoShare] of the height (the video is then letterboxed).
/// [immersive]: the whole height.
@visibleForTesting
double videoHeightFor(double width, double height, {required bool immersive, double share = maxVideoShare}) {
  if (immersive) return math.min(width * 9 / 16, height);
  return math.min(width * 9 / 16, height * share);
}

/// The video's share of a wide window's height while the transcript is open.
const transcriptVideoShare = 0.3;

/// The word sheet's width in landscape fullscreen, where it slides in from the
/// right of a [screenWidth] wide screen: wide enough for a long word on one line.
double wordPanelWidth(double screenWidth) => sidePanelWidth(screenWidth);

/// Hosts the YouTube player once and hands it to the layout; the overlay (gestures,
/// fullscreen subtitles and controls) is drawn by the player's controlsBuilder so it
/// follows the player into fullscreen.
class YoutubePlayerScaffoldLite extends ConsumerWidget {
  const YoutubePlayerScaffoldLite({
    super.key,
    required this.session,
    required this.builder,
    required this.onWord,
    required this.onSpeed,
    required this.onLeave,
    this.onTranscript,
    this.lookupWord,
    this.sidePanel = false,
  });
  final PlayerSession session;
  final void Function(String word, String line, BuildContext context, int wordIndex) onWord;
  final Widget Function(BuildContext context, Widget player) builder;

  /// See [PlayerOverlay.sidePanel].
  final bool sidePanel;

  /// Opens the speed sheet; leaves the video (Back on a sideways phone).
  final VoidCallback onSpeed, onLeave;

  /// Opens the transcript beside the picture (a sideways phone, whose page under
  /// the video is off screen).
  final VoidCallback? onTranscript;

  /// The word whose sheet is open.
  final String? lookupWord;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final player = YoutubePlayer(
      controller: session.controller,
      aspectRatio: 16 / 9,
      backgroundColor: StColors.black,
      enableFullScreenOnVerticalDrag: false,
      // Fullscreen only from the button: tablets and foldables can run in landscape
      // (Android 16 ignores the portrait lock there), and must not open videos fullscreen.
      autoFullScreen: false,
      controlsBuilder: (ctx, isFullscreen) =>
          PlayerOverlay(
            session: session,
            fullscreen: isFullscreen,
            onWord: onWord,
            onSpeed: onSpeed,
            onLeave: onLeave,
            onTranscript: onTranscript,
            lookupWord: lookupWord,
            sidePanel: sidePanel,
          ),
    );
    return builder(context, player);
  }
}

/// Gestures, subtitles and controls drawn over the video.
@visibleForTesting
class PlayerOverlay extends ConsumerStatefulWidget {
  const PlayerOverlay({
    super.key,
    required this.session,
    required this.fullscreen,
    required this.onWord,
    required this.onSpeed,
    required this.onLeave,
    this.onTranscript,
    this.lookupWord,
    this.sidePanel = false,
  });
  final PlayerSession session;

  /// Whether a side panel (the transcript, a word) covers the right of the
  /// landscape layout: the subtitles and the controls move left of it.
  final bool sidePanel;

  /// The native player's own fullscreen.
  final bool fullscreen;
  final void Function(String word, String line, BuildContext context, int wordIndex) onWord;
  final VoidCallback onSpeed, onLeave;

  /// See [YoutubePlayerScaffoldLite.onTranscript].
  final VoidCallback? onTranscript;

  /// The word whose sheet is open: highlighted, and in landscape the subtitles
  /// move left of the sheet, which slides in from the right.
  final String? lookupWord;

  /// Below this height the landscape controls sit in one bar at the bottom, so
  /// the middle of the picture (and the subtitles over it) stays clear.
  static const barBelowHeight = 480.0;

  @override
  ConsumerState<PlayerOverlay> createState() => _PlayerOverlayState();
}

class _PlayerOverlayState extends ConsumerState<PlayerOverlay> {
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
  bool? _wasLandscapeLayout;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Turning a phone sideways (or back) changes the layout: show the controls, so
    // the new one never starts as a bare picture.
    final landscape = _landscapeLayout(context);
    if (_wasLandscapeLayout != null && landscape != _wasLandscapeLayout) {
      _controls = true;
      _scheduleHide();
    }
    _wasLandscapeLayout = landscape;
  }

  /// The landscape fullscreen layout: subtitles over the picture, full controls.
  /// Web fullscreen uses it only when the screen is landscape; in portrait the
  /// screen draws subtitles below the video (see _portrait).
  bool _landscapeLayout(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return widget.fullscreen || (playerImmersive(context, s.pseudoFullscreen) && size.width > size.height);
  }

  // Controls fade out a few seconds after playback (re)starts, however it started.
  void _onSession() {
    if (s.playing != _wasPlaying) {
      _wasPlaying = s.playing;
      if (s.playing) _scheduleHide();
    }
    // Entering or leaving web fullscreen shows the controls (then they fade again),
    // so the new layout never starts as a blank picture (review #7).
    if (s.pseudoFullscreen != _wasFullscreen) {
      _wasFullscreen = s.pseudoFullscreen;
      if (mounted) setState(() => _controls = true);
      _scheduleHide();
    }
  }

  late bool _wasFullscreen = s.pseudoFullscreen;

  void _scheduleHide() {
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 4), () {
      // Screen-reader users keep the controls: hidden ones can't be reached.
      if (mounted && s.playing && !MediaQuery.accessibleNavigationOf(context)) setState(() => _controls = false);
    });
  }

  @override
  void dispose() {
    s.removeListener(_onSession);
    _hide?.cancel();
    super.dispose();
  }

  void _tap() {
    // A screen reader keeps the controls on a tap too: hidden, they offer only the
    // corner button and play / pause (QA round 6 iPhone).
    if (_controls && MediaQuery.accessibleNavigationOf(context)) return;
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
            final fullscreen = _landscapeLayout(context);
            // A sideways phone outside fullscreen: Back leaves the video, as the
            // page's own Back does (there is no fullscreen to exit).
            final sideways = fullscreen && !widget.fullscreen && !s.pseudoFullscreen;
            final bar = c.maxHeight < PlayerOverlay.barBelowHeight;
            // YouTube's loading cover is over the controls: they can't be seen or
            // tapped, so a screen reader must not offer them either (QA round 7
            // iPad L4). The screen draws its own loading layer (PlayerPending).
            final covered = s.playerLoading;
            // During an ad YouTube's own UI (Skip, "Visit advertiser") must take taps:
            // no mask, no gesture layer, no tap interceptor over the video.
            if (s.adShowing && s.playerState != PlayerState.cued && s.playerState != PlayerState.unStarted) {
              final inFullscreen = widget.fullscreen || s.pseudoFullscreen;
              return _AdOverlay(
                // Fullscreen and a sideways phone hide the screen's back button, and
                // natively the screen's is under the player: the overlay has one.
                showBack: fullscreen || inFullscreen || !kIsWeb,
                onBack: inFullscreen ? s.exitFullscreen : widget.onLeave,
                // No band under the video to say it: the label does.
                explain: fullscreen || s.pseudoFullscreen,
              );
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
                    // The fullscreen controls dim the picture; the subtitles stay bright
                    // above the dim. The dim never takes a tap.
                    if (fullscreen || s.pseudoFullscreen)
                      IgnorePointer(
                        child: AnimatedOpacity(
                          opacity: showControls ? 1 : 0,
                          duration: const Duration(milliseconds: 200),
                          child: ColoredBox(
                            color: Colors.black.withValues(alpha: fullscreen ? 0.25 : 0.35),
                            child: const SizedBox.expand(),
                          ),
                        ),
                      ),
                    // Controls are drawn over the subtitles so a subtitle line never
                    // hides a button, but only the buttons take taps: a word stays
                    // tappable with the controls shown, e.g. while paused (QA round 5 M1).
                    if (fullscreen && !covered && (s.cue != null || s.subtitlesMissing))
                      Positioned(
                        left: c.maxWidth * 0.1,
                        right: _subtitlesRight(context, c.maxWidth),
                        bottom: showControls ? (bar ? 76 : 58) : 20,
                        child: Center(
                          child: s.cue == null
                              ? playerStatusMessage(s, fontSize: 15)!
                              : BilingualLine(
                                  key: const ValueKey('overlay-subtitles'),
                                  en: s.cue!.en,
                                  tr: s.cue!.tr,
                                  showEn: prefs.showEn,
                                  showTr: prefs.showNative,
                                  highlight: widget.lookupWord,
                                  overlay: true,
                                  scale: 1.05 * prefs.subSize,
                                  onWord: (w, line, i) => widget.onWord(w, line, context, i),
                                ),
                        ),
                      ),
                    ExcludeSemantics(
                      excluding: covered,
                      child: AnimatedOpacity(
                        opacity: showControls ? 1 : 0,
                        duration: const Duration(milliseconds: 200),
                        child: IgnorePointer(
                          ignoring: !showControls,
                          // Any press on the controls keeps them up for another few seconds.
                          child: Listener(
                            onPointerDown: (_) => _scheduleHide(),
                            child: fullscreen
                                ? _fullscreenControls(prefs, width: c.maxWidth, bar: bar, sideways: sideways)
                                // Portrait web fullscreen: the same full set, sized for the
                                // video's width (review #7).
                                : s.pseudoFullscreen
                                ? _compactFullscreenControls(prefs, width: c.maxWidth)
                                : _portraitControls(),
                          ),
                        ),
                      ),
                    ),
                    // Natively the screen's back button is under the player (see
                    // _portrait); this one stays visible with or without controls.
                    if (!kIsWeb && !fullscreen && !s.pseudoFullscreen)
                      Positioned(left: 8, top: 8, child: _BackButton(onTap: widget.onLeave)),
                    // Hidden controls stay reachable for VoiceOver / TalkBack (QA round 4
                    // #6): invisible buttons where the real ones were.
                    if (!showControls && !covered)
                      HiddenPlayerControls(
                        playing: s.playing,
                        onPlayPause: s.togglePlay,
                        layout: fullscreen
                            ? (bar ? HiddenControlsLayout.fullscreenBar : HiddenControlsLayout.fullscreen)
                            : s.pseudoFullscreen
                            ? HiddenControlsLayout.compactFullscreen
                            : HiddenControlsLayout.portrait,
                        onFullscreen: s.enterFullscreen,
                        onExitFullscreen: sideways ? widget.onLeave : s.exitFullscreen,
                        exitLabel: sideways ? 'Back' : 'Exit fullscreen',
                      ),
                    if (_flash != null)
                      Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                          decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.6), borderRadius: BorderRadius.circular(999)),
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

  /// How much of the right of the [width] wide video a side panel covers: the
  /// word sheet or the transcript (0 while neither is open).
  double _panelCover(BuildContext context, double width) {
    if (widget.lookupWord == null && !widget.sidePanel) return 0;
    final screen = MediaQuery.sizeOf(context).width;
    final covered = wordPanelWidth(screen) - (screen - width) / 2;
    // The controls keep the room they need: Back and the tools, previous / play /
    // next and a scrubber in the bottom bar.
    return covered.clamp(0, math.max(0, width - _minControlsWidth)).toDouble();
  }

  /// The least width the landscape controls need left of a side panel.
  static const _minControlsWidth = 320.0;

  /// The subtitles' right inset in the [width] wide video: clear of a side panel
  /// while one is open, so the line stays readable (QA round 7 iPhone L2: the
  /// transcript panel cut it in half).
  double _subtitlesRight(BuildContext context, double width) {
    final inset = width * 0.1;
    final covered = _panelCover(context, width);
    if (covered == 0) return inset;
    return math.min(math.max(inset, covered + 16), width * 0.6);
  }

  Widget _portraitControls() => Stack(
    children: [
      Positioned(
        right: 8,
        top: 8,
        child: _RoundIcon(icon: Icons.fullscreen_rounded, label: 'Fullscreen', onTap: s.enterFullscreen),
      ),
      Center(child: _PlayPause(session: s, size: s.playing ? 56 : _pausedPlaySize)),
    ],
  );

  Widget _subToggles(PlayerPrefs prefs) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      _SubToggle(
        label: 'EN',
        on: prefs.showEn,
        onTap: () => ref.read(playerPrefsProvider.notifier).update(prefs.copyWith(showEn: !prefs.showEn)),
      ),
      const SizedBox(width: 8),
      _SubToggle(
        label: 'VI',
        on: prefs.showNative,
        onTap: () => ref.read(playerPrefsProvider.notifier).update(prefs.copyWith(showNative: !prefs.showNative)),
      ),
    ],
  );

  Widget _scrubber() => Row(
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
  );

  /// Landscape fullscreen (and a sideways phone): leave, title, the sentence tools
  /// (speed, loop, auto-pause, subtitles), previous / play / next sentence and a
  /// scrubber. On a short screen ([bar]) previous / play / next join the scrubber
  /// at the bottom, so the middle of the picture stays clear for the subtitles.
  Widget _fullscreenControls(PlayerPrefs prefs, {required double width, required bool bar, required bool sideways}) {
    final title = s.detail?.card.title ?? '';
    const side = 44.0;
    // Safe area: a notched iPhone held sideways keeps the buttons clear of the notch.
    final inset = MediaQuery.paddingOf(context);
    // A side panel open on the right: the controls and the scrubber stay left of it.
    final cover = _panelCover(context, width);
    final topRight = math.max(side + inset.right, cover + 8);
    final barRight = math.max(side + 12 + inset.right, cover + 12);
    final sentence = [
      _RoundIcon(icon: Icons.skip_previous_rounded, label: 'Previous sentence', onTap: s.previousSentence, size: bar ? 44 : 52),
      SizedBox(width: bar ? 12 : 64),
      _PlayPause(session: s, size: bar ? 48 : (s.playing ? 64 : _pausedPlaySize)),
      SizedBox(width: bar ? 12 : 64),
      _RoundIcon(icon: Icons.skip_next_rounded, label: 'Next sentence', onTap: s.nextSentence, size: bar ? 44 : 52),
    ];
    return Stack(
      children: [
        Positioned(
          left: side + inset.left,
          right: topRight,
          top: 14 + inset.top,
          child: Row(
            children: [
              sideways
                  ? _RoundIcon(icon: Icons.arrow_back_ios_new_rounded, label: 'Back', onTap: widget.onLeave)
                  : _RoundIcon(icon: Icons.fullscreen_exit_rounded, label: 'Exit fullscreen', onTap: s.exitFullscreen),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600),
                ),
              ),
              // The tools never push the row off the picture (a narrow window,
              // large text): the title gives way, then they shrink.
              ConstrainedBox(
                // (The row less Back's touch area and the gap after it.)
                constraints: BoxConstraints(maxWidth: math.max(0, width - side - inset.left - topRight - minTapTarget(context) - 8)),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // A sideways phone whose browser can hide its own bars (Android).
                      if (sideways && (ref.read(webFullscreenProvider)?.supported ?? false)) ...[
                        _RoundIcon(icon: Icons.fullscreen_rounded, label: 'Fullscreen', onTap: s.enterFullscreen),
                        const SizedBox(width: 8),
                      ],
                      // The transcript, beside the picture (QA round 6 Android L1).
                      if (sideways && widget.onTranscript != null) ...[
                        _OverlayChip(icon: Icons.subject_rounded, label: 'Transcript', onTap: widget.onTranscript!),
                        const SizedBox(width: 8),
                      ],
                      ..._sentenceTools(prefs),
                      _subToggles(prefs),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        if (!bar)
          Positioned.fill(
            right: cover,
            child: Center(
              child: Row(mainAxisSize: MainAxisSize.min, children: sentence),
            ),
          ),
        Positioned(
          left: side + 12 + inset.left,
          right: barRight,
          bottom: 12 + inset.bottom,
          child: bar
              ? Row(
                  children: [
                    ...sentence,
                    const SizedBox(width: 16),
                    Expanded(child: _scrubber()),
                  ],
                )
              : _scrubber(),
        ),
      ],
    );
  }

  /// Speed, loop and auto-pause over the picture, each followed by a gap.
  List<Widget> _sentenceTools(PlayerPrefs prefs) {
    final n = ref.read(playerPrefsProvider.notifier);
    return [
      _OverlayChip(text: '${formatRate(s.rate)}x', label: 'Playback speed', onTap: widget.onSpeed),
      const SizedBox(width: 8),
      _OverlayChip(icon: Icons.repeat_one_rounded, label: 'Loop this sentence', toggled: s.rules.loop, onTap: () => s.setLoop(!s.rules.loop)),
      const SizedBox(width: 8),
      _OverlayChip(
        icon: Icons.pause_circle_outline_rounded,
        label: 'Auto-pause after each sentence',
        toggled: s.rules.autoPause,
        onTap: () {
          s.setAutoPause(!s.rules.autoPause);
          n.update(prefs.copyWith(autoPause: s.rules.autoPause));
        },
      ),
      const SizedBox(width: 8),
    ];
  }

  /// Portrait web fullscreen: exit, the sentence tools where they fit (QA round 7
  /// iPad L2), subtitles, previous / play / next sentence and a scrubber, fitted in
  /// the 16:9 box of the video.
  Widget _compactFullscreenControls(PlayerPrefs prefs, {required double width}) {
    final narrow = width < 360;
    final tools = compactFullscreenTools(width - 16, minTapTarget(context));
    return Stack(
      children: [
        Positioned(
          left: 8,
          right: 8,
          top: 8,
          child: Row(
            children: [
              _RoundIcon(icon: Icons.fullscreen_exit_rounded, label: 'Exit fullscreen', onTap: s.exitFullscreen),
              const SizedBox(width: 8),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  // Large text: the row shrinks rather than overflow.
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Row(mainAxisSize: MainAxisSize.min, children: [if (tools) ..._sentenceTools(prefs), _subToggles(prefs)]),
                  ),
                ),
              ),
            ],
          ),
        ),
        Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _RoundIcon(icon: Icons.skip_previous_rounded, label: 'Previous sentence', onTap: s.previousSentence),
              SizedBox(width: narrow ? 24 : 36),
              _PlayPause(session: s, size: narrow ? 50 : 56),
              SizedBox(width: narrow ? 24 : 36),
              _RoundIcon(icon: Icons.skip_next_rounded, label: 'Next sentence', onTap: s.nextSentence),
            ],
          ),
        ),
        Positioned(left: 12, right: 12, bottom: 6, child: _scrubber()),
      ],
    );
  }
}

/// A sentence tool over the video (speed, loop, auto-pause): a 34 px chip with a
/// full-size touch target, styled like the EN / VI switches.
class _OverlayChip extends StatelessWidget {
  const _OverlayChip({this.icon, this.text, required this.label, required this.onTap, this.toggled});
  final IconData? icon;
  final String? text;
  final String label;
  final VoidCallback onTap;

  /// On / off for a toggle; null for a button.
  final bool? toggled;

  @override
  Widget build(BuildContext context) {
    final on = toggled == true;
    final fg = on ? StColors.green : Colors.white;
    void tap() {
      HapticFeedback.selectionClick();
      onTap();
    }

    return TapTarget(
      label: label,
      toggled: toggled,
      onTap: tap,
      child: Container(
        height: 34,
        constraints: const BoxConstraints(minWidth: 34),
        padding: EdgeInsets.symmetric(horizontal: text == null ? 0 : 10),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: on ? const Color(0xD90E2416) : Colors.black.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: on ? StColors.green : StColors.border),
        ),
        child: text == null
            ? Icon(icon, size: 18, color: fg)
            : Text(
                text!,
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: fg),
              ),
      ),
    );
  }
}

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

/// Our play button while paused: as big as YouTube's own centre button (0.18 of a
/// 402 pt wide box = 72 pt) and nearly opaque, so YouTube's never shows around it.
const _pausedPlaySize = 72.0;

class _RoundIcon extends StatelessWidget {
  const _RoundIcon({required this.icon, required this.label, required this.onTap, this.size = 44, this.opacity = 0.5});
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  /// The disc's diameter. Smaller than [minTapTarget], the disc keeps its look and
  /// answers touches over a full-size square (QA round 7 Android L4: 44 dp).
  final double size;

  /// Opacity of the black disc behind the icon.
  final double opacity;

  @override
  Widget build(BuildContext context) {
    final disc = Material(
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
    );
    final min = minTapTarget(context);
    return Semantics(
      button: true,
      label: label,
      child: size >= min
          ? disc
          : GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTap: onTap,
              child: SizedBox.square(dimension: min, child: Center(child: disc)),
            ),
    );
  }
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
  Widget build(BuildContext context) => TapTarget(
    label: '$label subtitles',
    toggled: on,
    onTap: onTap,
    // A 34 pt chip inside a full-size tap area, both ways (QA round 6: 44x34, 40x34).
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
    return ValueListenableBuilder<double>(valueListenable: widget.session.positionListenable, builder: (context, pos, _) => _bar(pos));
  }

  Widget _bar(double pos) {
    final s = widget.session;
    final dur = s.duration > 0 ? s.duration : 1.0;
    final v = (_drag ?? pos / dur).clamp(0.0, 1.0);
    final inactive = widget.dark ? Colors.white.withValues(alpha: 0.3) : context.pal.track;
    if (s.adShowing) {
      // No Slider during an ad: its value indicator lives in a page-size overlay
      // whose empty screen-reader node, on the web, sits over YouTube's frame and
      // takes the taps meant for its Skip button (QA round 7 iPad L5).
      return SizedBox(
        key: const ValueKey('progress-ad'),
        height: widget.dark ? 32 : 24,
        child: ExcludeSemantics(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Center(
              child: LinearProgressIndicator(value: v, minHeight: 3, color: StColors.green, backgroundColor: inactive, borderRadius: BorderRadius.zero),
            ),
          ),
        ),
      );
    }
    // Taller than it looks: the whole box takes drags (a thin bar is hard to hit).
    return SizedBox(
      height: widget.dark ? 32 : 24,
      child: SliderTheme(
        data: SliderThemeData(
          trackHeight: 3,
          activeTrackColor: StColors.green,
          inactiveTrackColor: inactive,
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
    // A 34 px pill that answers touches over a full-size target (QA round 6: 77x34).
    return TapTarget(
      onTap: onTap,
      button: false,
      child: FilledButton.icon(
        onPressed: onTap,
        icon: following ? const Icon(Icons.check_rounded, size: 16) : const SizedBox.shrink(),
        label: Text(following ? 'Following' : 'Follow'),
        style: FilledButton.styleFrom(
          backgroundColor: following ? p.raised : p.text,
          foregroundColor: following ? p.text : p.bg,
          minimumSize: const Size(0, 34),
          fixedSize: const Size.fromHeight(34),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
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
    // Each chip's touch area is full width (44 pt / 48 dp) where the row has room
    // (QA round 6: 32–36), sharing the gaps between the chips; a 320 pt phone gets
    // as much as fits.
    return LayoutBuilder(builder: (context, c) => _rowOf(context, s, n, controlRowTapWidth(c.maxWidth, minTapTarget(context))));
  }

  Widget _rowOf(BuildContext context, PlayerSession s, PlayerPrefsNotifier n, double hit) {
    return Row(
      children: [
        _Chip(hitWidth: hit, align: Alignment.centerLeft, icon: Icons.skip_previous_rounded, label: 'Previous sentence', onTap: s.previousSentence, square: true),
        _Chip(hitWidth: hit, text: '${formatRate(s.rate)}x', label: 'Playback speed', onTap: onSpeed),
        _Chip(
          hitWidth: hit,
          text: 'EN',
          label: 'English subtitles',
          toggle: true,
          on: prefs.showEn,
          strikeWhenOff: true,
          onTap: () => n.update(prefs.copyWith(showEn: !prefs.showEn)),
        ),
        _Chip(
          hitWidth: hit,
          text: 'VI',
          label: 'Vietnamese subtitles',
          toggle: true,
          on: prefs.showNative,
          strikeWhenOff: true,
          onTap: () => n.update(prefs.copyWith(showNative: !prefs.showNative)),
        ),
        _Chip(hitWidth: hit, icon: Icons.repeat_one_rounded, label: 'Loop this sentence', toggle: true, on: s.rules.loop, square: true, onTap: () => s.setLoop(!s.rules.loop)),
        Expanded(
          // iPhone SE: no room for the label (it used to shrink to "⏸ –"), so the
          // chip is an icon with a tooltip (QA round 4 #9).
          child: LayoutBuilder(
            builder: (context, c) {
              final iconOnly = autoPauseIconOnly(c.maxWidth, MediaQuery.textScalerOf(context));
              return Align(
                alignment: Alignment.centerLeft,
                child: _Chip(
                  key: const ValueKey('auto-pause'),
                  hitWidth: hit,
                  icon: Icons.pause_circle_outline_rounded,
                  text: iconOnly ? null : 'Auto-pause',
                  square: iconOnly,
                  tooltip: iconOnly ? 'Auto-pause' : null,
                  label: 'Auto-pause after each sentence',
                  toggle: true,
                  on: s.rules.autoPause,
                  onTap: () {
                    s.setAutoPause(!s.rules.autoPause);
                    n.update(prefs.copyWith(autoPause: s.rules.autoPause));
                  },
                ),
              );
            },
          ),
        ),
        _Chip(hitWidth: hit, align: Alignment.centerRight, icon: Icons.skip_next_rounded, label: 'Next sentence', onTap: s.nextSentence, square: true),
      ],
    );
  }
}

/// The space between two chips of the control row.
const _chipGap = 5.0;

/// How wide each chip of the player's control row is to touch, in a [row] that wide:
/// the full [min] size where the seven chips fit, else an equal share.
@visibleForTesting
double controlRowTapWidth(double row, double min) => math.min(min, row / 7);

/// The narrowest the "Auto-pause" chip can be with a readable label.
const _autoPauseMinWidth = 96.0;

/// Whether the Auto-pause chip shows only its icon (with a tooltip): when [room]
/// can't fit a readable label at the learner's text size, e.g. an iPhone SE or
/// 130% text (QA round 4 #9), rather than a label cut to "⏸ –".
@visibleForTesting
bool autoPauseIconOnly(double room, TextScaler scaler) => room < scaler.scale(_autoPauseMinWidth);

class _Chip extends StatelessWidget {
  const _Chip({
    super.key,
    this.icon,
    this.text,
    required this.label,
    required this.onTap,
    this.toggle = false,
    this.on = false,
    this.square = false,
    this.strikeWhenOff = false,
    this.tooltip,
    this.hitWidth = 0,
    this.align = Alignment.center,
  });
  final IconData? icon;
  final String? text;
  final String label;
  final VoidCallback onTap;
  final bool toggle, on, square, strikeWhenOff;

  /// The least width of the touch area; the chip is drawn centred in it, with at
  /// least [_chipGap] / 2 on each side (the gap between two chips).
  final double hitWidth;

  /// Where the chip sits in a wider touch area: the row's first and last chips
  /// keep to its edges, lined up with the page.
  final Alignment align;

  /// Shown on long press (icon-only chips).
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final active = toggle && on;
    final fg = active ? p.accent : (toggle && strikeWhenOff ? p.muted : p.text);
    void tap() {
      HapticFeedback.selectionClick();
      onTap();
    }

    // 36 px to look at, 44 / 48 tall to touch (QA round 4 #21) and [hitWidth] wide.
    final chip = TapTarget(
      label: label,
      toggled: toggle ? on : null,
      width: false,
      onTap: tap,
      child: ConstrainedBox(
        constraints: BoxConstraints(minWidth: hitWidth),
        child: Align(
          alignment: align,
          widthFactor: 1,
          heightFactor: 1,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: _chipGap / 2),
            child: Material(
              color: active ? p.accentSoft : p.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
                side: BorderSide(color: active ? p.accent : p.border),
              ),
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: tap,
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
          ),
        ),
      ),
    );
    return tooltip == null ? chip : Tooltip(message: tooltip, child: chip);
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
                // The title never breaks; the detail gives way at large text sizes (round 4 #11).
                const Text('Transcript', maxLines: 1, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'EN + ${nativeLang.toUpperCase()} · $count lines',
                    textAlign: TextAlign.end,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: p.muted),
                  ),
                ),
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
                  onTap: () => pushReplacementInHistory(context, '/watch/${v.id}'),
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
                            Text([v.channel.title, formatDuration(v.durationSec)].join(' · '), style: TextStyle(fontSize: 12, color: p.muted)),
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
  Widget build(BuildContext context) => ConstrainedBox(
    // A phone held sideways has less height than the options need: they scroll.
    constraints: BoxConstraints(maxHeight: SheetRoom.limit(context, MediaQuery.sizeOf(context).height * 0.9)),
    child: Material(
      // A Material (not a decorated box) so the rows' ink shows.
      color: context.pal.sheet,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      child: Padding(
        padding: EdgeInsets.fromLTRB(8, 12, 8, 20 + MediaQuery.paddingOf(context).bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Text(
                title,
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: context.pal.text),
              ),
            ),
            Flexible(child: SingleChildScrollView(child: child)),
          ],
        ),
      ),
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
  const _AdOverlay({required this.showBack, required this.onBack, this.explain = false});
  final bool showBack;
  final VoidCallback onBack;

  /// Says that the video continues after the ad, where there is no band under the
  /// video to say it (a phone held sideways, fullscreen: QA round 7 iPhone M1).
  final bool explain;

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
                child: Text(
                  explain ? 'Ad · Your video continues after it.' : 'Ad',
                  style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700),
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

/// What the player says in place of subtitles, or null: an ad is playing, the
/// player didn't load (with a way to try again), YouTube can't play the video, or
/// its subtitles aren't ready. Shown in the band under the video, and centred over
/// the picture where there is no band (a phone held sideways, the web fullscreen).
@visibleForTesting
Widget? playerStatusMessage(PlayerSession s, {double fontSize = 13}) {
  if (s.adShowing) {
    return Text(
      'Ad. Your video continues after it.',
      textAlign: TextAlign.center,
      style: TextStyle(color: StColors.muted, fontSize: fontSize),
    );
  }
  if (s.playerStuck) {
    return PointerInterceptor(
      child: TextButton(
        key: const ValueKey('player-retry'),
        onPressed: s.reloadPlayer,
        child: Text(
          "The video didn't load. Tap to try again.",
          textAlign: TextAlign.center,
          style: TextStyle(color: StColors.text, fontSize: fontSize),
        ),
      ),
    );
  }
  if (s.playerError != null) {
    return Text(
      "YouTube can't play this video right now. Try another one.",
      textAlign: TextAlign.center,
      style: TextStyle(color: StColors.muted, fontSize: fontSize),
    );
  }
  if (s.subtitlesMissing) {
    return Text(
      'Subtitles for this video are being prepared.',
      textAlign: TextAlign.center,
      style: TextStyle(color: StColors.muted, fontSize: fontSize),
    );
  }
  return null;
}

/// Drawn over the player while YouTube's loading cover is up ([PlayerSession.playerLoading]),
/// which hides and blocks our controls: a loading sign while the player loads.
/// Where the page under the video is hidden ([immersive]: a phone held sideways,
/// the web fullscreen) it also has the way back, and says what went wrong (the
/// player didn't load, YouTube refused the video), which the page's band would
/// say (QA round 7 iPhone M1: a black screen with no way out).
@visibleForTesting
class PlayerPending extends StatelessWidget {
  const PlayerPending({super.key, required this.session, required this.immersive, required this.onBack});
  final PlayerSession session;
  final bool immersive;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final s = session;
    final loading = s.playerLoading && !s.playerStuck && s.playerError == null;
    final message = immersive && !loading ? playerStatusMessage(s, fontSize: 15) : null;
    final inset = MediaQuery.paddingOf(context);
    return Stack(
      children: [
        if (loading)
          Center(
            child: Semantics(
              label: 'Loading the video',
              child: const SizedBox(
                key: ValueKey('player-loading'),
                width: 36,
                height: 36,
                child: CircularProgressIndicator(strokeWidth: 3, color: Colors.white),
              ),
            ),
          )
        else if (message != null)
          Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: DecoratedBox(
                decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.6), borderRadius: BorderRadius.circular(12)),
                child: Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8), child: message),
              ),
            ),
          ),
        if (immersive) Positioned(left: 16 + inset.left, top: 12 + inset.top, child: _BackButton(onTap: onBack)),
      ],
    );
  }
}
