import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/colors.dart';
import '../../data/repository.dart';
import '../../widgets/common.dart';
import '../../widgets/logo.dart';
import 'feed_controller.dart';
import 'video_card.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  FeedTab _tab = FeedTab.forYou;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final cont = ref.watch(continueProvider).value;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: Row(children: [LogoWordmark()]),
            ),
            SizedBox(
              height: 56,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                children: [
                  for (final t in FeedTab.values) ...[
                    _TabPill(label: t.label, selected: t == _tab, onTap: () => setState(() => _tab = t)),
                    const SizedBox(width: 8),
                  ],
                ],
              ),
            ),
            Expanded(
              child: IndexedStack(
                index: _tab.index,
                children: [
                  for (final t in FeedTab.values) _FeedList(tab: t, onSwitchTab: (t) => setState(() => _tab = t)),
                ],
              ),
            ),
            if (cont != null) ContinueBar(video: cont),
            Divider(height: 1, color: p.raised),
          ],
        ),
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
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? p.text : p.surface,
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Center(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                  color: selected ? p.bg : p.text,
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
    if (!s.loadedOnce && s.loading) return const _Skeleton();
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
          : const MessageView(
              icon: Icons.video_library_outlined,
              title: 'No videos yet',
              body: 'New videos are being prepared. Check back soon.',
            );
    }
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
        child: ListView.separated(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 24),
          itemCount: s.items.length + (s.hasMore ? 1 : 0),
          separatorBuilder: (_, _) => const SizedBox(height: 20),
          itemBuilder: (context, i) {
            if (i >= s.items.length) {
              return const Padding(
                padding: EdgeInsets.all(16),
                child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
              );
            }
            return VideoCardTile(video: s.items[i]);
          },
        ),
      ),
    );
  }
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
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [box(14), const SizedBox(height: 6), box(12, w: 160)],
                ),
              ),
            ],
          ),
          const SizedBox(height: 22),
        ],
      ],
    );
  }
}
