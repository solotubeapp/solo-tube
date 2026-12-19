import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/discover_models.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import 'channel_widgets.dart';
import 'follow_controller.dart';
import '../../widgets/nav.dart';

/// Profile > Channels you follow (design: FollowingChannels): mute bell per channel.
class FollowingScreen extends ConsumerWidget {
  const FollowingScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final list = ref.watch(followedChannelsProvider);
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 10, 8, 0),
              child: Row(
                children: [
                  IconButton(
                    onPressed: () => popOrGo(context, '/profile'),
                    icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
                    tooltip: 'Back',
                  ),
                  const Expanded(
                    child: Text('Channels you follow', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                  ),
                ],
              ),
            ),
            Expanded(
              child: list.when(
                loading: () => const Center(child: CircularProgressIndicator(strokeWidth: 2)),
                error: (_, _) => MessageView(
                  icon: Icons.wifi_off_rounded,
                  title: "Can't load your channels",
                  body: 'Check your connection and try again.',
                  action: 'Try again',
                  onAction: () => ref.invalidate(followedChannelsProvider),
                ),
                data: (channels) => channels.isEmpty
                    ? MessageView(
                        icon: Icons.person_add_alt_rounded,
                        title: 'No channels yet',
                        body: 'Tap Follow on a channel you like. We tell you when it posts a new video with subtitles.',
                        action: 'Find channels',
                        onAction: () => context.push('/search'),
                      )
                    : RefreshIndicator(
                        onRefresh: () => ref.refresh(followedChannelsProvider.future),
                        child: ListView(
                          physics: const AlwaysScrollableScrollPhysics(), // a short list can be pulled too
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                          children: [
                            Text(
                              'Tap the bell to mute alerts for a channel. You get at most 3 alerts a day.',
                              style: TextStyle(fontSize: 13, height: 1.5, color: p.muted),
                            ),
                            const SizedBox(height: 12),
                            Container(
                              decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(16)),
                              clipBehavior: Clip.antiAlias,
                              child: Column(children: [for (final c in channels) _ChannelRow(channel: c)]),
                            ),
                            const SizedBox(height: 12),
                            _SuggestButton(onTap: () => showSuggestChannelSheet(context, ref)),
                          ],
                        ),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ChannelRow extends ConsumerWidget {
  const _ChannelRow({required this.channel});
  final ChannelSummary channel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final following = ref.watch(followControllerProvider.select((s) => s.isFollowing(channel.id, fallback: true)));
    final latest = channel.latestVideoAt;
    final meta = [
      if (channel.topicName.isNotEmpty) channel.topicName,
      if (latest != null) latestVideoMeta(latest),
    ].join(' · ');
    return InkWell(
      onTap: () => context.push('/channel/${channel.id}'),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            ChannelAvatar(channel: channel.ref, size: 42),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    channel.title,
                    maxLines: 2, // long names wrap once before they are cut
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 15, height: 1.3, fontWeight: FontWeight.w600),
                  ),
                  if (meta.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      meta,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, height: 1.35, color: p.muted),
                    ),
                  ],
                ],
              ),
            ),
            // The bell's touch target is 6 px wider than the bell on each side: the
            // gaps to look at stay 8 and 6 px.
            if (following) ...[const SizedBox(width: 2), MuteBellButton(channel: channel.ref, muted: channel.muted, size: 36)] else const SizedBox(width: 8),
            // Dense, so a name like "Marques Brownlee" stays on one line (review #29).
            FollowPill(channelId: channel.id, title: channel.title, following: true, dense: true),
          ],
        ),
      ),
    );
  }
}

class _SuggestButton extends StatelessWidget {
  const _SuggestButton({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: p.border),
        ),
        child: Row(
          children: [
            Icon(Icons.add_rounded, size: 20, color: p.text2),
            const SizedBox(width: 10),
            Text(
              'Suggest a channel for Solo Tube',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: p.text2),
            ),
          ],
        ),
      ),
    );
  }
}
