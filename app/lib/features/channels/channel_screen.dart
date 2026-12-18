import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/providers.dart';
import '../../data/repository.dart';
import '../../models/discover_models.dart';
import '../../models/models.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import 'channel_widgets.dart';
import 'follow_controller.dart';

final channelProvider = FutureProvider.autoDispose.family<ChannelSummary, String>((ref, id) => ref.read(repositoryProvider).channel(id));

class ChannelVideosState {
  const ChannelVideosState({this.items = const [], this.cursor, this.loading = false, this.loadedOnce = false, this.error});
  final List<VideoCard> items;
  final String? cursor;
  final bool loading, loadedOnce;
  final Object? error;
}

/// A channel's videos in one order, paged.
class ChannelVideosNotifier extends Notifier<ChannelVideosState> {
  ChannelVideosNotifier(this.arg);
  final (String, ChannelSort) arg;

  @override
  ChannelVideosState build() {
    Future.microtask(_load);
    return const ChannelVideosState(loading: true);
  }

  Future<void> _load({bool more = false}) async {
    if (more && (state.loading || state.cursor == null)) return;
    state = ChannelVideosState(items: state.items, cursor: state.cursor, loading: true, loadedOnce: state.loadedOnce);
    try {
      final page = await ref.read(repositoryProvider).channelVideos(arg.$1, sort: arg.$2, cursor: more ? state.cursor : null);
      final seen = more ? {for (final v in state.items) v.id} : <String>{};
      state = ChannelVideosState(
        items: [if (more) ...state.items, ...page.items.where((v) => !seen.contains(v.id))],
        cursor: page.nextCursor,
        loadedOnce: true,
      );
    } catch (e) {
      state = ChannelVideosState(items: state.items, cursor: state.cursor, loadedOnce: true, error: e);
    }
  }

  Future<void> loadMore() => _load(more: true);
  Future<void> refresh() => _load();
}

final channelVideosProvider = NotifierProvider.autoDispose.family<ChannelVideosNotifier, ChannelVideosState, (String, ChannelSort)>(
  ChannelVideosNotifier.new,
);

/// A channel page (design: Channel): who it is, follow + alerts, its videos newest or
/// easiest first.
class ChannelScreen extends ConsumerStatefulWidget {
  const ChannelScreen({super.key, required this.channelId});
  final String channelId;

  @override
  ConsumerState<ChannelScreen> createState() => _ChannelScreenState();
}

class _ChannelScreenState extends ConsumerState<ChannelScreen> {
  ChannelSort _sort = ChannelSort.latest;

  @override
  Widget build(BuildContext context) {
    final ch = ref.watch(channelProvider(widget.channelId));
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ch.when(
          loading: () => const Center(child: CircularProgressIndicator(strokeWidth: 2)),
          error: (e, _) => Column(
            children: [
              const _BackRow(),
              Expanded(
                child: e is NotFoundException
                    ? const MessageView(icon: Icons.search_off_rounded, title: 'Channel not found', body: 'It may have been removed from Solo Tube.')
                    : MessageView(
                        icon: Icons.wifi_off_rounded,
                        title: "Can't load this channel",
                        body: 'Check your connection and try again.',
                        action: 'Try again',
                        onAction: () => ref.invalidate(channelProvider(widget.channelId)),
                      ),
              ),
            ],
          ),
          data: (c) => _content(c),
        ),
      ),
    );
  }

  Widget _content(ChannelSummary c) {
    final p = context.pal;
    final key = (c.id, _sort);
    final vids = ref.watch(channelVideosProvider(key));
    final following = ref.watch(followControllerProvider.select((s) => s.isFollowing(c.id, fallback: c.following)));
    final meta = [
      if (c.levelRange.isNotEmpty) c.levelRange,
      '${c.videoCount} video${c.videoCount == 1 ? '' : 's'}',
      if (c.subscriberCount > 0) '${compactCount(c.subscriberCount)} subscribers',
    ].join(' · ');
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n.metrics.extentAfter < 600) ref.read(channelVideosProvider(key).notifier).loadMore();
        return false;
      },
      child: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          const _BackRow(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            child: Row(
              children: [
                ChannelAvatar(channel: c.ref, size: 56),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        c.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800, letterSpacing: -0.3),
                      ),
                      const SizedBox(height: 2),
                      Text(meta, style: TextStyle(fontSize: 13, color: p.muted)),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (c.description.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
              child: Text(
                c.description.trim(),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 14, height: 1.5, color: p.text2),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
            child: Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 44,
                    child: FilledButton(
                      onPressed: () => toggleFollow(context, ref, c.id, !following, title: c.title),
                      style: FilledButton.styleFrom(
                        backgroundColor: following ? p.surface : p.primaryFill,
                        foregroundColor: following ? p.text : p.primaryInk,
                        shape: const StadiumBorder(),
                        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, fontFamily: 'Inter'),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (following) ...[const Icon(Icons.check_rounded, size: 18), const SizedBox(width: 6)],
                          Text(following ? 'Following' : 'Follow'),
                        ],
                      ),
                    ),
                  ),
                ),
                if (following) ...[const SizedBox(width: 10), MuteBellButton(channel: c.ref, muted: c.muted, size: 44)],
              ],
            ),
          ),
          const SizedBox(height: 16),
          _SortTabs(value: _sort, onChanged: (s) => setState(() => _sort = s)),
          Divider(height: 1, color: p.raised),
          if (!vids.loadedOnce)
            const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
          else if (vids.items.isEmpty)
            Padding(
              padding: const EdgeInsets.all(32),
              child: Text(
                vids.error != null ? "Can't load videos. Pull to try again." : 'No videos with subtitles yet. Follow to hear when one is ready.',
                textAlign: TextAlign.center,
                style: TextStyle(color: p.muted),
              ),
            )
          else ...[
            for (final v in vids.items)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                child: VideoRow(video: v),
              ),
            if (vids.cursor != null) const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
          ],
        ],
      ),
    );
  }
}

class _BackRow extends StatelessWidget {
  const _BackRow();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(6, 10, 6, 6),
    child: Align(
      alignment: Alignment.centerLeft,
      child: IconButton(
        onPressed: () => context.canPop() ? context.pop() : context.go('/home'),
        icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
        tooltip: 'Back',
      ),
    ),
  );
}

class _SortTabs extends StatelessWidget {
  const _SortTabs({required this.value, required this.onChanged});
  final ChannelSort value;
  final ValueChanged<ChannelSort> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    Widget tab(ChannelSort s, String label) {
      final on = s == value;
      return Semantics(
        selected: on,
        button: true,
        child: InkWell(
          onTap: () => onChanged(s),
          child: Container(
            padding: const EdgeInsets.fromLTRB(0, 8, 0, 10),
            margin: const EdgeInsets.only(right: 22),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: on ? p.text : Colors.transparent, width: 2)),
            ),
            child: Text(
              label,
              style: TextStyle(fontSize: 15, fontWeight: on ? FontWeight.w700 : FontWeight.w600, color: on ? p.text : p.muted),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(children: [tab(ChannelSort.latest, 'Latest'), tab(ChannelSort.easiest, 'Easiest first')]),
    );
  }
}

/// Keeps StColors referenced for the accent used by level badges in rows.
