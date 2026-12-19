import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_frame.dart';
import '../../core/connectivity.dart';
import '../../core/events.dart';
import '../../core/platform/browser_bar.dart';
import '../../core/providers.dart';
import '../../models/clip.dart';
import '../../models/models.dart';
import '../../theme/app_theme.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../auth/guest_prompt.dart';
import '../offline/offline_view.dart';
import '../share/share_card.dart';
import '../share/share_screen.dart';
import '../translate/word_sheet.dart';
import 'clip_logic.dart';
import 'clip_player.dart';
import 'clip_text.dart';
import 'clip_view.dart';
import 'clips_controller.dart';
import '../../widgets/sheet_or_panel.dart';
import '../../widgets/speed_choices.dart';
import '../../widgets/sheets.dart';

const _clipsBg = Color(0xFF181818);

/// The Clips tab: For You | Following, one 16:9 clip per page, swipe up for the next.
/// Always dark, like the player.
///
/// The address names the clip on screen (`/clips?c=<id>`), so a reload or a copied
/// address opens that clip, as `/clip/<id>` does (QA round 4 #22: a shared clip's
/// address became the generic /clips).
class ClipsFeedScreen extends ConsumerStatefulWidget {
  const ClipsFeedScreen({super.key, this.linkedClip});

  /// The clip named in the address (?c=), put on screen when it isn't already.
  final String? linkedClip;

  @override
  ConsumerState<ClipsFeedScreen> createState() => _ClipsFeedScreenState();
}

class _ClipsFeedScreenState extends ConsumerState<ClipsFeedScreen> {
  ClipTab _tab = ClipTab.forYou;

  @override
  void initState() {
    super.initState();
    // A shared clip opens in For You (route /clip/:id).
    ref.listenManual(clipsFeedProvider(ClipTab.forYou).select((s) => s.focusSeq), (_, _) {
      if (mounted && _tab != ClipTab.forYou) setState(() => _tab = ClipTab.forYou);
    });
    _openLinked();
  }

  @override
  void didUpdateWidget(ClipsFeedScreen old) {
    super.didUpdateWidget(old);
    if (widget.linkedClip != old.linkedClip) _openLinked();
  }

  /// The id of the clip on screen in [tab], if any.
  String? _shownIn(ClipTab tab) {
    final s = ref.read(clipsFeedProvider(tab));
    return s.index < s.items.length ? s.items[s.index].id : null;
  }

  /// A reload or an opened address with ?c=: puts that clip on screen (For You),
  /// unless it is there already. A clip that is gone just leaves the feed.
  Future<void> _openLinked() async {
    final id = widget.linkedClip;
    if (id == null || id.isEmpty || _shownIn(_tab) == id) return;
    try {
      final clip = await ref.read(repositoryProvider).clip(id);
      if (!mounted || _shownIn(_tab) == id) return;
      ref.read(clipsFeedProvider(ClipTab.forYou).notifier).focus(clip);
    } catch (_) {}
  }

  /// Keeps ?c= on the clip on screen while Clips is the page shown. Replaces the
  /// address without a history entry: each swipe is not a page for Back.
  void _showInAddress(String? id) {
    if (id == null || id == widget.linkedClip) return;
    // After the frame: the feed can change while a frame is being built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || id != _shownIn(_tab)) return;
      final router = GoRouter.maybeOf(context);
      final at = router?.routerDelegate.currentConfiguration.uri;
      if (router == null || at?.path != '/clips' || at?.queryParameters['c'] == id) return;
      Router.neglect(context, () => router.go(Uri(path: '/clips', queryParameters: {'c': id}).toString()));
    });
  }

  void _select(ClipTab t) {
    if (t == _tab) return;
    HapticFeedback.selectionClick();
    setState(() => _tab = t);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(clipsFeedProvider(_tab).select((s) => s.index < s.items.length ? s.items[s.index].id : null), (_, id) => _showInAddress(id));
    return Theme(
      data: buildTheme(Brightness.dark),
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: withBrowserBar(SystemUiOverlayStyle.light, _clipsBg),
        child: Scaffold(
          backgroundColor: _clipsBg,
          body: SafeArea(
            bottom: false,
            child: Column(
              children: [
                SizedBox(
                  height: 56,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      for (final t in ClipTab.values) ...[
                        if (t != ClipTab.values.first) const SizedBox(width: 22),
                        _TabLabel(label: t.label, selected: t == _tab, onTap: () => _select(t)),
                      ],
                    ],
                  ),
                ),
                Expanded(
                  child: ClipsPager(key: ValueKey(_tab), tab: _tab, onBrowseForYou: () => _select(ClipTab.forYou)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TabLabel extends StatelessWidget {
  const _TabLabel({required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ChoiceSemantics(
    selected: selected,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      // 48 px to touch on every platform (QA round 7 Android L4: 61x47 and 76x47).
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Container(
            padding: const EdgeInsets.only(bottom: 6),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: selected ? Colors.white : Colors.transparent, width: 2)),
            ),
            child: Text(
              label,
              style: TextStyle(fontSize: 16, fontWeight: selected ? FontWeight.w800 : FontWeight.w600, color: selected ? Colors.white : const Color(0xB3FFFFFF)),
            ),
          ),
        ),
      ),
    ),
  );
}

/// The vertical clip pager of one tab. It owns a small pool of players: the current
/// clip and the next one (cued at its start, so swiping is instant); others are
/// disposed as they scroll away. Playback pauses whenever the tab is not on screen
/// (another tab, a pushed route, the app in the background) or a word sheet is open.
class ClipsPager extends ConsumerStatefulWidget {
  const ClipsPager({super.key, required this.tab, required this.onBrowseForYou});
  final ClipTab tab;
  final VoidCallback onBrowseForYou;

  @override
  ConsumerState<ClipsPager> createState() => _ClipsPagerState();
}

class _ClipsPagerState extends ConsumerState<ClipsPager> with WidgetsBindingObserver {
  late final PageController _pages;
  final _pool = <String, ClipPlayback>{};
  int _current = 0;
  bool _tickerOn = true;
  bool _appResumed = true;
  bool _sheetOpen = false;
  String? _lookupWord;
  bool _hint = false;

  /// The room under the current clip's lines, where its sheets keep it (see
  /// [ClipView.linesRoom]).
  final _linesRoom = ValueNotifier<double?>(null);
  Timer? _hintTimer;

  /// The player of the clip on screen, kept here because dispose() cannot read providers.
  ClipPlayback? _shown;

  ClipFeedNotifier get _feed => ref.read(clipsFeedProvider(widget.tab).notifier);

  /// Whether the current clip may play.
  bool get _active => _tickerOn && _appResumed && !_sheetOpen;

  @override
  void initState() {
    super.initState();
    _current = ref.read(clipsFeedProvider(widget.tab)).index;
    _pages = PageController(initialPage: _current);
    WidgetsBinding.instance.addObserver(this);
    _hint = ref.read(localStoreProvider).settings['clips_swipe_hint'] != true;
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncPool());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Off when another tab of the shell is shown, or a route covers this one.
    final on = TickerMode.valuesOf(context).enabled;
    if (on != _tickerOn) {
      _tickerOn = on;
      _applyPlayback();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    if (resumed != _appResumed) {
      _appResumed = resumed;
      _applyPlayback();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _hintTimer?.cancel();
    _shown?.leave();
    for (final p in _pool.values) {
      p.dispose();
    }
    _pool.clear();
    _pages.dispose();
    _linesRoom.dispose();
    super.dispose();
  }

  List<Clip> get _items => ref.read(clipsFeedProvider(widget.tab)).items;

  ClipPlayback? get _currentPlayback {
    final items = _items;
    return _current < items.length ? _pool[items[_current].id] : null;
  }

  /// Keeps players for the current and the next clip only, and plays the current one
  /// when the tab is visible.
  void _syncPool() {
    if (!mounted) return;
    final items = _items;
    final wanted = <String, Clip>{
      for (final i in [_current, _current + 1])
        if (i >= 0 && i < items.length) items[i].id: items[i],
    };
    // Players that scrolled away: paused now, disposed once their page has rebuilt
    // without them (the video widget must leave the tree before its controller closes).
    final gone = [
      for (final id in _pool.keys.toList())
        if (!wanted.containsKey(id)) _pool.remove(id)!,
    ];
    for (final p in gone) {
      unawaited(p.pause());
    }
    final factory = ref.read(clipPlaybackFactoryProvider);
    final rate = ref.read(playerPrefsProvider).rate;
    var added = false;
    for (final e in wanted.entries) {
      if (_pool.containsKey(e.key)) continue;
      _pool[e.key] = factory(e.value, onEvent: _onClipEvent, rate: rate);
      added = true;
    }
    _applyPlayback();
    if (added || gone.isNotEmpty) setState(() {});
    if (gone.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final p in gone) {
          p.dispose();
        }
      });
    }
  }

  void _applyPlayback() {
    final current = _shown = _currentPlayback;
    for (final p in _pool.values) {
      if (p == current && _active) {
        unawaited(p.play());
      } else {
        unawaited(p.pause());
      }
    }
  }

  void _onPage(int i) {
    final items = _items;
    _currentPlayback?.leave();
    _current = i;
    if (i < items.length) {
      _feed.setIndex(i);
    } else {
      // The loading page at the end: a first page too short to prefetch from (one
      // clip) never asked for more, and the spinner stayed up for good.
      unawaited(_feed.loadMore());
    }
    if (_hint && i > 0) _dismissHint();
    _syncPool();
  }

  void _dismissHint() {
    _hintTimer?.cancel();
    if (!_hint) return;
    setState(() => _hint = false);
    unawaited(ref.read(localStoreProvider).mergeSettings({'clips_swipe_hint': true}));
  }

  void _onClipEvent(Clip clip, ClipEvent e, double positionSec) {
    final s = ref.read(clipsFeedProvider(widget.tab));
    final rank = s.items.indexWhere((c) => c.id == clip.id);
    ref
        .read(eventsProvider)
        .log(
          e.type,
          videoId: clip.videoId,
          surface: 'clips_${widget.tab.path}',
          rank: rank < 0 ? null : rank,
          requestId: s.requestIds[clip.id],
          positionSec: positionSec,
          props: {'clip_id': clip.id, ...e.props},
        );
    if (e.type == 'clip_view') unawaited(ref.read(localStoreProvider).markClipSeen(clip.id));
  }

  // Actions -------------------------------------------------------------------

  Future<void> _openWord(Clip clip, String word, Cue cue, int wordIndex) async {
    final pb = _pool[clip.id];
    HapticFeedback.selectionClick();
    final wasPlaying = pb?.playing ?? false;
    setState(() {
      _lookupWord = word;
      _sheetOpen = true;
    });
    _applyPlayback();
    var replayed = false;
    // A phone held sideways shows the clip's lines beside the video: the word sheet
    // slides in over the (paused) video from the left, so the line with the word
    // stays in view (QA round 6 iPhone M1); otherwise a bottom sheet. Chosen again
    // when the phone is turned while it is open.
    // The Watch page opens its panel on the right instead, on purpose: there the
    // subtitles are over the picture and move left of the panel, while here the
    // lines are the right-hand column, which a panel on the right would cover.
    // The lines move right of the panel where it is wider than the video
    // (ClipLayout.panelOverlap, QA round 7 iPhone L3).
    await showSheetOrPanel<void>(
      context: context,
      panel: (c) => FrameInfo.of(c).phoneLandscape || ClipLayout.isSideBySide(MediaQuery.sizeOf(c)),
      side: PanelSide.left,
      panelTheme: buildTheme(Brightness.dark),
      // A tablet held sideways: the sheet stays below the clip's lines (QA round 8
      // iPad L1).
      room: _linesRoom,
      builder: (_) => WordSheet(
        word: word,
        // Closing resumes the clip unless the learner had paused it themselves.
        resumesVideo: wasPlaying || !(pb?.userPaused ?? true),
        sentence: cue.en,
        wordIndex: wordIndex,
        videoId: clip.videoId,
        at: cue.start,
        cue: cue,
        video: clip.video,
        onReplay: pb == null
            ? null
            : () {
                replayed = true;
                pb.replayFrom(cue.start);
              },
      ),
    );
    if (!mounted) return;
    setState(() {
      _lookupWord = null;
      _sheetOpen = false;
    });
    // Closing resumes the clip (unless the learner had paused it themselves).
    if (wasPlaying || replayed || !(pb?.userPaused ?? true)) _applyPlayback();
  }

  Future<void> _pickSpeed(ClipPlayback pb) async {
    final current = ref.read(playerPrefsProvider).rate;
    final r = await showAppSheet<double>(
      context: context,
      // A tablet held sideways: below the clip's lines, which a list of speeds
      // would cover; the speeds are a row of chips there (QA round 8 iPad M2).
      // A Material (not a decorated box) so the rows' ink shows.
      builder: (ctx) => LiveSheetRoom(
        room: _linesRoom,
        child: Material(
        color: StColors.sheet,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
        child: Padding(
          // Clear of the home indicator, with a margin (QA round 4 #10).
          padding: EdgeInsets.fromLTRB(8, 12, 8, 20 + MediaQuery.paddingOf(ctx).bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Text(
                  'Playback speed',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: StColors.text),
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  child: SpeedChoices(current: current, onPick: (r) => Navigator.pop(ctx, r), textColor: StColors.text, checkColor: StColors.green),
                ),
              ),
            ],
          ),
        ),
      ),
      ),
    );
    if (r == null || !mounted) return;
    for (final p in _pool.values) {
      unawaited(p.setRate(r));
    }
    final prefs = ref.read(playerPrefsProvider);
    await ref.read(playerPrefsProvider.notifier).update(prefs.copyWith(rate: r));
  }

  Future<void> _toggleSave(Clip clip) async {
    HapticFeedback.lightImpact();
    final saved = await ref.read(savedClipsProvider.notifier).toggle(clip);
    _onClipEvent(clip, ClipEvent(saved ? 'clip_save' : 'clip_unsave'), (_pool[clip.id]?.position.value ?? clip.startSec) - clip.startSec);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(saved ? 'Clip saved' : 'Removed from saved clips'),
          duration: const Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
          margin: _overVideo(clip),
        ),
      );
    if (saved) await showGuestPrompt(context, ref);
  }

  /// A message about the clip floats over the bottom of its video, not over the
  /// "Watch full video" button at the bottom of the page (QA round 5 Android L8),
  /// nor over the captions and controls in between; side by side, only as wide as
  /// the video (QA round 6 Android L3: it covered the controls beside it).
  EdgeInsets? _overVideo(Clip clip) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    final video = _videoRect(context, BoxConstraints.tight(box.size), clip);
    // The snack bar floats up from the bottom of the page (the top of the tab bar).
    final fromBottom = box.size.height - video.bottom + 12;
    return EdgeInsets.fromLTRB(
      video.left + 16,
      0,
      math.max(16, box.size.width - video.right + 16),
      fromBottom.clamp(16, box.size.height).toDouble(),
    );
  }

  Future<void> _toggleFollow(Clip clip) async {
    HapticFeedback.lightImpact();
    final follows = ref.read(clipFollowsProvider.notifier);
    final next = !follows.isFollowing(clip);
    try {
      await follows.set(clip, next);
      ref.read(eventsProvider).log(next ? 'follow' : 'unfollow', videoId: clip.videoId, surface: 'clips_${widget.tab.path}', props: {'clip_id': clip.id});
      // The other tab's list is out of date now (this one keeps its clips in place).
      final other = widget.tab == ClipTab.forYou ? ClipTab.following : ClipTab.forYou;
      ref.invalidate(clipsFeedProvider(other));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Couldn't update. Check your connection.")));
    }
  }

  /// Share: the clip's story card (wave 3), whose link opens this clip in Clips. The
  /// Share screen covers the tab, which pauses the clip.
  Future<void> _share(Clip clip) async {
    _onClipEvent(clip, const ClipEvent('clip_share'), (_pool[clip.id]?.position.value ?? clip.startSec) - clip.startSec);
    await showShareCard(context, ClipCardData(clip));
  }

  void _watchFull(Clip clip) {
    HapticFeedback.selectionClick();
    final pb = _pool[clip.id];
    final at = pb == null ? clip.startSec : pb.position.value.clamp(clip.startSec, clip.endSec).toDouble();
    unawaited(pb?.pause());
    _onClipEvent(clip, const ClipEvent('clip_open_video'), at - clip.startSec);
    context.push('/watch/${clip.videoId}?t=${at.floor()}');
  }

  // Build ---------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(clipsFeedProvider(widget.tab));
    ref.listen(clipsFeedProvider(widget.tab).select((s) => s.items), (prev, next) {
      if (prev == null || prev.isEmpty) {
        _current = _current.clamp(0, next.isEmpty ? 0 : next.length - 1);
        if (_pages.hasClients && _pages.page?.round() != _current) _pages.jumpToPage(_current);
      }
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncPool());
    });
    // A shared clip was put on screen (route /clip/:id): show it.
    ref.listen(clipsFeedProvider(widget.tab).select((s) => s.focusSeq), (_, _) {
      final i = ref.read(clipsFeedProvider(widget.tab)).index;
      _currentPlayback?.leave();
      _current = i;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_pages.hasClients && _pages.page?.round() != i) _pages.jumpToPage(i);
        _syncPool();
      });
    });

    // Wave 3: a request that could not reach the server means the app is offline;
    // once it is back, the feed reloads on its own (no tap on Try again needed).
    ref.listen(clipsFeedProvider(widget.tab), (_, next) {
      if (next.loading) return;
      if (next.error != null) {
        ref.read(networkStatusProvider.notifier).report(next.error);
      } else if (next.loadedOnce) {
        ref.read(networkStatusProvider.notifier).reportOk();
      }
    });
    ref.listen(networkStatusProvider.select((n) => n.online), (was, online) {
      if (was == false && online) {
        final f = ref.read(clipsFeedProvider(widget.tab));
        if (f.error == null || f.loading) return;
        f.items.isEmpty ? _feed.refresh() : _feed.loadMore();
      }
    });

    if (s.items.isEmpty) {
      if (!s.loadedOnce || s.loading) return const Center(child: CircularProgressIndicator(color: StColors.text, strokeWidth: 2.5));
      if (s.error != null && (isNetworkError(s.error) || !ref.watch(networkStatusProvider).online)) {
        return OfflineView(onRetry: _feed.refresh);
      }
      if (s.error != null) {
        return MessageView(
          icon: Icons.wifi_off_rounded,
          title: "Couldn't load clips",
          body: 'Check your connection and try again.',
          action: 'Try again',
          onAction: _feed.refresh,
        );
      }
      return widget.tab == ClipTab.following
          ? MessageView(
              icon: Icons.subscriptions_outlined,
              title: 'No clips from channels you follow',
              body: 'Follow a channel from any clip or video, and its new clips show up here.',
              action: 'Browse For You',
              onAction: widget.onBrowseForYou,
            )
          : MessageView(
              icon: Icons.smart_display_outlined,
              title: 'No clips yet',
              body: 'Clips are cut from new videos every day. Check back soon.',
              action: 'Refresh',
              onAction: _feed.refresh,
            );
    }

    final actions = ClipActions(onWord: _openWord, onSpeed: _pickSpeed, onSave: _toggleSave, onShare: _share, onFollow: _toggleFollow, onWatchFull: _watchFull);
    final tail = s.hasMore || s.loading || s.error != null;
    return LayoutBuilder(
      builder: (context, box) => Stack(
        children: [
          PageView.builder(
            controller: _pages,
            scrollDirection: Axis.vertical,
            allowImplicitScrolling: true, // keeps the next page built: its player preloads
            onPageChanged: _onPage,
            itemCount: s.items.length + (tail ? 1 : 0),
            itemBuilder: (context, i) {
              if (i >= s.items.length) {
                return s.error != null
                    ? MessageView(icon: Icons.wifi_off_rounded, title: "Couldn't load more clips", action: 'Try again', onAction: _feed.loadMore)
                    : const Center(child: CircularProgressIndicator(color: StColors.text, strokeWidth: 2.5));
              }
              final clip = s.items[i];
              return ClipView(
                key: ValueKey(clip.id),
                clip: clip,
                playback: _pool[clip.id],
                actions: actions,
                highlight: i == _current ? _lookupWord : null,
                linesRoom: i == _current ? _linesRoom : null,
              );
            },
          ),
          // Over the bottom of the video, clear of the subtitle and control rows.
          if (_hint && s.items.length > 1)
            Builder(
              builder: (context) {
                final video = _videoRect(context, box, s.items[_current.clamp(0, s.items.length - 1)]);
                final place = swipeHintPlace(video);
                if (place == null) return const SizedBox.shrink();
                return Positioned(
                  left: video.left,
                  width: video.width,
                  top: place.top,
                  child: IgnorePointer(
                    child: _SwipeHint(compact: place.compact, onShown: () => _hintTimer ??= Timer(const Duration(seconds: 6), _dismissHint)),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}

/// Where the current clip's video is ([ClipLayout] may shrink it or move it to
/// the side): the swipe hint sits over its bottom.
Rect _videoRect(BuildContext context, BoxConstraints box, Clip clip) {
  final container = ProviderScope.containerOf(context);
  final prefs = container.read(playerPrefsProvider);
  final lang = container.read(profileProvider).nativeLang;
  final window = ClipWindow(clip, container.read(clipTrackProvider((clip.videoId, lang))).value ?? const []);
  final captions = clipCaptionHeight(
    window,
    width: ClipLayout.captionWidth(box.biggest),
    scale: prefs.subSize,
    scaler: MediaQuery.textScalerOf(context),
    showEn: prefs.showEn,
    showTr: prefs.showNative,
  );
  return ClipLayout.of(context, box.biggest, captions).videoRect(box.biggest);
}

/// Where the swipe hint goes over a [video] (its top, and whether it is the
/// compact one): over the bottom of the video, under the clip's centre button, so
/// it never covers it (QA round 8 iPhone L3, Android L3: a short video box at small
/// heights or large text). Null when even the compact hint doesn't fit there: it
/// isn't shown then (swiping is how a vertical feed works anyway).
@visibleForTesting
({double top, bool compact})? swipeHintPlace(Rect video) {
  final belowButton = video.center.dy + clipCentreSize(video.width) / 2 + 6;
  final top = video.bottom - _SwipeHint.height - 12;
  if (top >= belowButton) return (top: top, compact: false);
  final compactTop = video.bottom - _SwipeHint.compactHeight - 4;
  if (compactTop >= belowButton) return (top: compactTop, compact: true);
  return null;
}

/// "Swipe up for next", shown on the first visit until the learner swipes.
class _SwipeHint extends StatefulWidget {
  const _SwipeHint({required this.onShown, this.compact = false});
  final VoidCallback onShown;

  /// Smaller, for a short video.
  final bool compact;

  static const height = 34.0, compactHeight = 26.0;

  @override
  State<_SwipeHint> createState() => _SwipeHintState();
}

class _SwipeHintState extends State<_SwipeHint> with SingleTickerProviderStateMixin {
  late final AnimationController _a = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat(reverse: true);

  @override
  void initState() {
    super.initState();
    widget.onShown();
  }

  @override
  void dispose() {
    _a.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Center(
    child: AnimatedBuilder(
      animation: _a,
      builder: (context, child) => Transform.translate(offset: Offset(0, -6 * Curves.easeInOut.transform(_a.value)), child: child),
      child: Container(
        height: widget.compact ? _SwipeHint.compactHeight : _SwipeHint.height,
        padding: EdgeInsets.symmetric(horizontal: widget.compact ? 10 : 14),
        decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.7), borderRadius: BorderRadius.circular(999)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.keyboard_arrow_up_rounded, color: Colors.white, size: widget.compact ? 16 : 18),
            const SizedBox(width: 4),
            Text(
              'Swipe up for next',
              maxLines: 1,
              style: TextStyle(color: Colors.white, fontSize: widget.compact ? 12 : 13, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
    ),
  );
}
