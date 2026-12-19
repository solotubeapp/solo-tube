import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/connectivity.dart'; // wave 3: offline
import '../../theme/colors.dart';
import '../../core/providers.dart';
import '../../data/repository.dart';
import '../../models/level.dart';
import '../../models/models.dart';
import '../../widgets/common.dart';
import '../../widgets/logo.dart';
import '../../widgets/tap_target.dart';
import 'feed_controller.dart';
// Search + new-video notifications (wave 2)
import '../notifications/notifications_screen.dart';
import '../search/search_screen.dart';
// Wave 3: seasonal themes + offline.
import '../offline/offline_view.dart';
import '../onboarding/topics_repick.dart';
import '../seasonal/seasonal_controller.dart';
import '../seasonal/seasonal_home.dart';
import 'video_card.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  FeedTab _tab = FeedTab.forYou;
  final _logoKey = GlobalKey(debugLabel: 'home-logo');
  final _chipsKey = GlobalKey(debugLabel: 'home-chip-row');

  /// Tabs whose list is scrolled: cards then pass under the chip row, which gets a
  /// background and a hairline so a cut-off card never shows between the chips.
  final _scrolled = <FeedTab>{};

  @override
  void initState() {
    super.initState();
    // A learner left with fewer than 3 topics by a retired one is asked once to pick again.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) maybeAskToRepickTopics(context, ref);
    });
  }

  bool _onScroll(ScrollNotification n, FeedTab t) {
    if (n.depth != 0 || n.metrics.axis != Axis.vertical) return false;
    final under = n.metrics.pixels > 0.5;
    if (under != _scrolled.contains(t)) setState(() => under ? _scrolled.add(t) : _scrolled.remove(t));
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final cont = ref.watch(continueProvider).value;
    // Wave 3: back online, reload the lists that failed.
    ref.listen(networkStatusProvider.select((s) => s.online), (was, online) {
      if (was == false && online) {
        for (final t in FeedTab.values) {
          if (ref.read(feedProvider(t)).error != null) ref.read(feedProvider(t).notifier).refresh();
        }
        ref.invalidate(continueProvider);
      }
    });
    return Scaffold(
      body: Stack(
        children: [
          // Wave 3: seasonal art + effect; its particles keep off the logo and the chips (#24).
          Positioned.fill(child: SeasonalHomeDecoration(keepClear: [_logoKey, _chipsKey])),
          SafeArea(
            bottom: false,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                  child: Row(children: [LogoWordmark(key: _logoKey), const Spacer(), const NotificationBell()]),
                ),
                const HomeSearchBar(), // wave 2: search
                AnimatedContainer(
                  key: const ValueKey('home-chips'),
                  duration: const Duration(milliseconds: 150),
                  height: 56,
                  decoration: BoxDecoration(
                    border: Border(bottom: BorderSide(color: _scrolled.contains(_tab) ? p.border : p.border.withValues(alpha: 0))),
                  ),
                  child: ListView(
                    key: _chipsKey,
                    scrollDirection: Axis.horizontal,
                    // The pills are 32 px to look at; each answers taps over the strip's
                    // full height (QA round 4 #21). 1 px on top balances the bottom border.
                    padding: const EdgeInsets.fromLTRB(16, 1, 16, 0),
                    children: [
                      for (final t in FeedTab.values) ...[
                        _TabPill(label: t.label, selected: t == _tab, onTap: () => setState(() => _tab = t)),
                        const SizedBox(width: 8),
                      ],
                    ],
                  ),
                ),
                OfflineBanner(onRetry: () => ref.read(feedProvider(_tab).notifier).refresh()), // wave 3
                Expanded(
                  child: IndexedStack(
                    index: _tab.index,
                    children: [
                      for (final t in FeedTab.values)
                        NotificationListener<ScrollNotification>(
                          onNotification: (n) => _onScroll(n, t),
                          child: _FeedList(tab: t, onSwitchTab: (t) => setState(() => _tab = t)),
                        ),
                    ],
                  ),
                ),
                if (cont != null) ContinueBar(video: cont),
                Divider(height: 1, color: p.raised),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TabPill extends StatelessWidget {
  const _TabPill({required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return ChoiceSemantics(
      selected: selected,
      child: TapTarget(
        onTap: onTap,
        width: false,
        child: SizedBox(
          height: 32,
          child: Material(
            color: selected ? p.text : p.surface,
            borderRadius: BorderRadius.circular(999),
            child: InkWell(
              borderRadius: BorderRadius.circular(999),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Center(
                  widthFactor: 1,
                  child: Text(
                    label,
                    style: TextStyle(fontSize: 14, fontWeight: selected ? FontWeight.w700 : FontWeight.w600, color: selected ? p.bg : p.text),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FeedList extends ConsumerWidget {
  const _FeedList({required this.tab, required this.onSwitchTab});
  final FeedTab tab;
  final ValueChanged<FeedTab> onSwitchTab;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(feedProvider(tab));
    final ctrl = ref.read(feedProvider(tab).notifier);
    // Wave 3: a request that could not reach the server means the app is offline.
    ref.listen(feedProvider(tab), (_, next) {
      if (next.loading) return;
      if (next.error != null) {
        ref.read(networkStatusProvider.notifier).report(next.error);
      } else if (next.loadedOnce) {
        ref.read(networkStatusProvider.notifier).reportOk();
      }
    });
    if (!s.loadedOnce && s.loading) return const _Skeleton();
    if (s.items.isEmpty && s.error != null && (isNetworkError(s.error) || !ref.watch(networkStatusProvider).online)) {
      return OfflineView(onRetry: ctrl.refresh);
    }
    if (s.items.isEmpty && s.error != null) {
      return MessageView(
        icon: Icons.wifi_off_rounded,
        title: "Can't load videos",
        body: 'Check your connection and try again.',
        action: 'Try again',
        onAction: ctrl.refresh,
      );
    }
    if (s.items.isEmpty) {
      return tab == FeedTab.following
          ? MessageView(
              icon: Icons.person_add_alt_rounded,
              title: 'Follow channels you like',
              body: 'Tap Follow under any video. New videos from those channels show up here, with subtitles ready.',
              action: 'Find videos',
              onAction: () => onSwitchTab(FeedTab.forYou),
            )
          : const MessageView(icon: Icons.video_library_outlined, title: 'No videos yet', body: 'New videos are being prepared. Check back soon.');
    }
    // Wave 3: the season's playlist heads For You.
    final pack = tab == FeedTab.forYou ? ref.watch(activeSeasonProvider) : null;
    // Review #8: For You says so when nothing in it is at the learner's level.
    final level = ref.watch(profileProvider.select((p) => p.level));
    final headers = [
      if (pack != null && pack.hasPlaylist) const SeasonalPlaylistBanner(), // wave 3: themed playlist
      if (tab == FeedTab.forYou && nothingAtLevel(s.items.map((v) => v.level), level)) _LevelGapNotice(level: level, items: s.items),
    ];
    return RefreshIndicator(
      onRefresh: () async {
        await ctrl.refresh();
        ref.invalidate(continueProvider);
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n.metrics.extentAfter < 800) ctrl.loadMore();
          return false;
        },
        child: LayoutBuilder(
          builder: (context, c) {
            // A tablet's wider column shows the cards in a grid (QA round 5 iPad H2).
            final columns = feedColumns(c.maxWidth, scaler: MediaQuery.textScalerOf(context));
            final rows = (s.items.length / columns).ceil();
            return ListView.separated(
              // A small gap under the chips, so the first card never touches them.
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              itemCount: rows + (s.hasMore ? 1 : 0) + headers.length,
              separatorBuilder: (_, i) => SizedBox(height: i < headers.length ? 16 : 20),
              itemBuilder: (context, i) {
                if (i < headers.length) return headers[i];
                i -= headers.length;
                if (i >= rows) {
                  return const Padding(
                    padding: EdgeInsets.all(16),
                    child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                  );
                }
                if (columns == 1) return VideoCardTile(video: s.items[i]);
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var k = 0; k < columns; k++) ...[
                      if (k > 0) const SizedBox(width: _gridGap),
                      Expanded(child: i * columns + k < s.items.length ? VideoCardTile(video: s.items[i * columns + k], titleLines: 3) : const SizedBox.shrink()),
                    ],
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }
}

const _gridGap = 16.0;

/// The narrowest a video card of the two-column grid may be (at 100% text): a
/// narrower one cut titles and channel names with "…" (QA round 6 iPad L3, split
/// view at 640: 290 px cards), and 315-336 px ones still cut the channel line
/// ("Veritasium · Science & Explaine…", QA round 7 iPad L1, split view at 678-720).
/// Two columns start at 748 px, which keeps them on an iPad in portrait (768); a
/// grid card's title may take a third line.
const minGridCardWidth = 350.0;

/// Video cards per row in a feed [width] wide (with its 16 px padding each side):
/// two where each card gets [minGridCardWidth] at the text size in use, else one.
@visibleForTesting
int feedColumns(double width, {TextScaler scaler = TextScaler.noScaling}) {
  final card = (width - 32 - _gridGap) / 2;
  return card >= scaler.scale(minGridCardWidth) ? 2 : 1;
}

class _Skeleton extends StatelessWidget {
  const _Skeleton();

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    Widget box(double h, {double? w, double r = 8}) => Container(
      height: h,
      width: w,
      decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(r)),
    );
    return ListView(
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 0),
      children: [
        for (var i = 0; i < 3; i++) ...[
          AspectRatio(aspectRatio: 16 / 9, child: box(0, r: 14)),
          const SizedBox(height: 10),
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(color: p.surface, shape: BoxShape.circle),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [box(14), const SizedBox(height: 6), box(12, w: 160)]),
              ),
            ],
          ),
          const SizedBox(height: 22),
        ],
      ],
    );
  }
}

/// "Not many videos at your level yet" (review #8): the feed has nothing in the
/// learner's CEFR band, so say what the cards are instead of letting the first
/// screen after onboarding contradict it.
class _LevelGapNotice extends StatelessWidget {
  const _LevelGapNotice({required this.level, required this.items});
  final double level;
  final List<VideoCard> items;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final cefr = cefrOf(level);
    final harder = items.every((v) => bandGap(v.level, level) > 0);
    final easier = items.every((v) => bandGap(v.level, level) < 0);
    final body = harder
        ? 'These are the closest to $cefr, a step or two harder. Tap any word you don’t know for its meaning, or slow the video down.'
        : easier
        ? 'These are the closest to $cefr, a bit easier than your level: good for building speed.'
        : 'These are the closest to $cefr. Tap any word you don’t know for its meaning.';
    return Container(
      key: const ValueKey('level-gap-notice'),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: p.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(Icons.signal_cellular_alt_rounded, size: 20, color: p.accent),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text('Not many $cefr videos yet', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, height: 1.3)),
                ),
                const SizedBox(height: 4),
                Text(body, style: TextStyle(fontSize: 13, height: 1.45, color: p.text2)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
