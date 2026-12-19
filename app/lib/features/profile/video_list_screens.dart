import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/models.dart';
import '../../models/profile_models.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../channels/channel_widgets.dart';
import 'profile_providers.dart';
import 'saved_videos.dart';
import '../../widgets/nav.dart';

/// Back arrow + title, as on the other Profile sub-pages.
class ProfilePageHeader extends StatelessWidget {
  const ProfilePageHeader(this.title, {super.key, this.fallback = '/profile'});
  final String title;

  /// Where Back goes when the page was opened directly (a link, a reload).
  final String fallback;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(6, 10, 8, 4),
    child: Row(
      children: [
        IconButton(
          onPressed: () => popOrGo(context, fallback),
          icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
          tooltip: 'Back',
        ),
        Expanded(
          child: Semantics(
            header: true,
            child: Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          ),
        ),
      ],
    ),
  );
}

String _channelLine(VideoCard v, String when) => [if (v.channel.title.isNotEmpty) v.channel.title, when].join(' · ');

/// Profile > Saved videos: the "Save for later" list, most recently saved first.
class SavedVideosScreen extends ConsumerStatefulWidget {
  const SavedVideosScreen({super.key});

  @override
  ConsumerState<SavedVideosScreen> createState() => _SavedVideosScreenState();
}

class _SavedVideosScreenState extends ConsumerState<SavedVideosScreen> {
  @override
  void initState() {
    super.initState();
    // Saves made on other devices.
    Future.microtask(() => mounted ? ref.read(savedVideosProvider.notifier).sync() : null);
  }

  @override
  Widget build(BuildContext context) {
    final list = ref.watch(savedVideosProvider);
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const ProfilePageHeader('Saved videos'),
            Expanded(
              child: list.isEmpty
                  ? MessageView(
                      icon: Icons.bookmark_border_rounded,
                      title: 'No saved videos yet',
                      body: 'Tap ⋮ on a video and choose Save for later. It waits for you here.',
                      action: 'Find videos',
                      onAction: () => context.go('/home'),
                    )
                  : RefreshIndicator(
                      onRefresh: () => ref.read(savedVideosProvider.notifier).sync(),
                      child: ListView.builder(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.only(bottom: 32),
                        itemCount: list.length,
                        itemBuilder: (_, i) {
                          final v = list[i];
                          return Padding(
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                            child: VideoRow(key: ValueKey(v.video.id), video: v.video, meta: _channelLine(v.video, formatDuration(v.video.durationSec))),
                          );
                        },
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Profile > Watch history: videos the learner watched, most recent first.
class WatchHistoryScreen extends ConsumerWidget {
  const WatchHistoryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final s = ref.watch(watchHistoryProvider);
    Widget body;
    if (!s.loadedOnce) {
      body = const Center(child: CircularProgressIndicator(strokeWidth: 2));
    } else if (s.items.isEmpty && s.error != null) {
      body = MessageView(
        icon: Icons.wifi_off_rounded,
        title: "Can't load your history",
        body: 'Check your connection and try again.',
        action: 'Try again',
        onAction: () => ref.read(watchHistoryProvider.notifier).refresh(),
      );
    } else if (s.items.isEmpty) {
      body = MessageView(
        icon: Icons.history_rounded,
        title: 'Nothing watched yet',
        body: 'Videos you watch show up here, so you can pick up where you left off.',
        action: 'Find videos',
        onAction: () => context.go('/home'),
      );
    } else {
      final now = DateTime.now();
      body = NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n.metrics.extentAfter < 600) ref.read(watchHistoryProvider.notifier).loadMore();
          return false;
        },
        child: RefreshIndicator(
          onRefresh: () => ref.read(watchHistoryProvider.notifier).refresh(),
          child: ListView.builder(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.only(bottom: 32),
            itemCount: s.items.length + (s.cursor != null ? 1 : 0),
            itemBuilder: (_, i) {
              if (i == s.items.length) {
                return const Padding(
                  padding: EdgeInsets.all(16),
                  child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                );
              }
              final ListedVideo v = s.items[i];
              final when = v.video.completed ? 'Watched ${timeAgo(v.at, now: now)}' : 'Last watched ${timeAgo(v.at, now: now)}';
              return Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: VideoRow(key: ValueKey(v.video.id), video: v.video, meta: _channelLine(v.video, when)),
              );
            },
          ),
        ),
      );
    }
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const ProfilePageHeader('Watch history'),
            if (s.items.isNotEmpty && s.error != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Text("Couldn't refresh. Showing what was loaded.", style: TextStyle(fontSize: 12, color: p.muted)),
              ),
            Expanded(child: body),
          ],
        ),
      ),
    );
  }
}
