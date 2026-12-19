import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/providers.dart';
import '../../models/discover_models.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../channels/channel_widgets.dart';
import 'notifications_controller.dart';
import 'notification_settings_sheet.dart';
import '../../widgets/nav.dart';

/// The inbox (design: Notifications, NotificationsEmpty). Opening it marks everything
/// read; the dots stay for this visit so the learner sees what is new.
class NotificationsScreen extends ConsumerStatefulWidget {
  const NotificationsScreen({super.key});

  @override
  ConsumerState<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends ConsumerState<NotificationsScreen> {
  bool _marked = false;

  @override
  void initState() {
    super.initState();
    // A first read loads the list itself; a list kept from an earlier visit is reloaded.
    if (ref.read(inboxProvider).loadedOnce) Future.microtask(() => ref.read(inboxProvider.notifier).refresh());
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final s = ref.watch(inboxProvider);
    if (s.loadedOnce && !s.loading && !_marked && s.error == null) {
      _marked = true;
      Future.microtask(() => ref.read(inboxProvider.notifier).markAllRead());
    }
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
                    onPressed: () => popOrGo(context, '/home'),
                    icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
                    tooltip: 'Back',
                  ),
                  const Expanded(
                    child: Text('Notifications', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                  ),
                  if (s.items.isNotEmpty)
                    IconButton(
                      onPressed: () => showNotificationSettingsSheet(context),
                      icon: Icon(Icons.settings_outlined, color: p.muted),
                      tooltip: 'Notification settings',
                    ),
                ],
              ),
            ),
            Expanded(child: _body(context, s)),
          ],
        ),
      ),
    );
  }

  Widget _body(BuildContext context, InboxState s) {
    final ctrl = ref.read(inboxProvider.notifier);
    if (!s.loadedOnce) return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    if (s.items.isEmpty && s.error != null) {
      return MessageView(
        icon: Icons.wifi_off_rounded,
        title: "Can't load notifications",
        body: 'Check your connection and try again.',
        action: 'Try again',
        onAction: ctrl.refresh,
      );
    }
    if (s.items.isEmpty) {
      return MessageView(
        icon: Icons.notifications_none_rounded,
        title: 'You’re all caught up',
        body: 'New videos from channels you follow will appear here once their subtitles are ready.',
        action: 'Find channels',
        onAction: () => context.push('/search'),
      );
    }
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    String section(DateTime t) {
      final l = t.toLocal();
      if (!l.isBefore(today)) return 'Today';
      if (!l.isBefore(today.subtract(const Duration(days: 6)))) return 'This week';
      return 'Earlier';
    }

    final rows = <Widget>[];
    String? last;
    for (final it in s.items) {
      final sec = section(it.createdAt);
      if (sec != last) {
        rows.add(_SectionTitle(sec, first: last == null));
        last = sec;
      }
      rows.add(_InboxRow(item: it, nativeLang: ref.read(profileProvider).nativeLang));
    }
    if (s.hasMore) rows.add(const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator(strokeWidth: 2))));
    return RefreshIndicator(
      onRefresh: ctrl.refresh,
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n.metrics.extentAfter < 600) ctrl.loadMore();
          return false;
        },
        child: ListView(padding: const EdgeInsets.only(top: 8, bottom: 24), children: rows),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text, {required this.first});
  final String text;
  final bool first;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(36, first ? 4 : 12, 16, 4),
    child: Text(
      text,
      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: context.pal.muted),
    ),
  );
}

class _InboxRow extends StatelessWidget {
  const _InboxRow({required this.item, required this.nativeLang});
  final InboxItem item;
  final String nativeLang;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final v = item.video;
    final title = v?.title ?? '';
    // An old upload is the channel's latest video, not a new post (QA round 5, iPhone L2).
    final text = !isNewVideo(v?.publishedAt ?? item.createdAt)
        ? '’s latest video: “$title”'
        : item.read
        ? ' posted: “$title”'
        : ' posted a new video with EN + ${nativeLang.toUpperCase()} subtitles: “$title”';
    return InkWell(
      onTap: v == null ? null : () => context.push('/watch/${v.id}'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(padding: const EdgeInsets.only(top: 6), child: UnreadDot(visible: !item.read)),
            const SizedBox(width: 12),
            ChannelAvatar(channel: item.channel, size: 40),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: item.channel.title,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        TextSpan(text: text),
                      ],
                    ),
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14, height: 1.4, color: p.text),
                  ),
                  const SizedBox(height: 4),
                  Text(timeAgo(item.createdAt), style: TextStyle(fontSize: 12, color: p.muted)),
                ],
              ),
            ),
            if (v != null) ...[
              const SizedBox(width: 12),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  width: 88,
                  height: 50,
                  child: ThumbImage(videoId: v.id, url: v.thumbnailUrl, background: p.surface),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Bell with the unread badge (Home header).
class NotificationBell extends ConsumerWidget {
  const NotificationBell({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final n = ref.watch(unreadCountProvider);
    return Semantics(
      button: true,
      label: n == 0 ? 'Notifications' : 'Notifications, $n unread',
      excludeSemantics: true,
      child: IconButton(
        onPressed: () => context.push('/notifications'),
        icon: Stack(
          clipBehavior: Clip.none,
          children: [
            const Icon(Icons.notifications_none_rounded, size: 26),
            if (n > 0)
              Positioned(
                right: 1,
                top: 1,
                child: Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    color: StColors.green,
                    shape: BoxShape.circle,
                    border: Border.all(color: context.pal.bg, width: 1.5),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
