import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/events.dart';
import '../../models/discover_models.dart';
import '../../models/models.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../../widgets/tap_target.dart';
import '../profile/video_menu.dart';
import 'follow_controller.dart';

/// "2 hours ago", "yesterday", "3 days ago", "2 weeks ago"...
String timeAgo(DateTime t, {DateTime? now}) {
  final d = (now ?? DateTime.now()).difference(t);
  if (d.inMinutes < 1) return 'just now';
  if (d.inMinutes < 60) return d.inMinutes == 1 ? '1 minute ago' : '${d.inMinutes} minutes ago';
  if (d.inHours < 24) return d.inHours == 1 ? '1 hour ago' : '${d.inHours} hours ago';
  if (d.inDays == 1) return 'yesterday';
  if (d.inDays < 7) return '${d.inDays} days ago';
  if (d.inDays < 30) return d.inDays < 14 ? 'last week' : '${d.inDays ~/ 7} weeks ago';
  if (d.inDays < 365) return d.inDays < 60 ? 'last month' : '${d.inDays ~/ 30} months ago';
  return d.inDays < 730 ? 'last year' : '${d.inDays ~/ 365} years ago';
}

/// "new video today", "new video 3 days ago"; past [newVideoWindow] it is the
/// channel's "latest video 6 years ago", not news (QA round 5, iPhone L2).
String latestVideoMeta(DateTime t, {DateTime? now}) {
  final ago = timeAgo(t, now: now);
  if (!isNewVideo(t, now: now)) return 'latest video $ago';
  return 'new video ${ago == 'just now' ? 'today' : ago}';
}

/// "12.4K", "1.2M"
String compactCount(int n) {
  String one(double v) => v >= 100 ? v.toStringAsFixed(0) : v.toStringAsFixed(1).replaceAll(RegExp(r'\.0$'), '');
  if (n >= 1000000) return '${one(n / 1000000)}M';
  if (n >= 1000) return '${one(n / 1000)}K';
  return '$n';
}

/// Room the "⋮" menu takes beside a [VideoRow].
const videoRowMenuWidth = 48.0;

/// The thumbnail of a [VideoRow] [width] wide (menu included when [menu]): 150 px,
/// narrower on small phones so the title keeps 132 px and wraps more than one or two
/// words to a line (QA round 5, iPhone L4: 320 wide). Never under 96 px.
double videoRowThumbWidth(double width, {bool menu = true}) => (width - (menu ? videoRowMenuWidth : 0) - 12 - 132).clamp(96.0, 150.0);

/// A video as a compact row: 150 px thumbnail with the level badge, title, meta and
/// (wave 2, Profile) the "⋮" menu with Save for later.
class VideoRow extends StatelessWidget {
  const VideoRow({super.key, required this.video, this.onOpen, this.meta, this.menu = true, this.menuShowsChannel = true});
  final VideoCard video;
  final VoidCallback? onOpen;

  /// Replaces the "channel · topic · duration" line (e.g. "Watched yesterday").
  final String? meta;

  /// Show the "⋮" menu; [menuShowsChannel] offers "Go to channel" in it.
  final bool menu, menuShowsChannel;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) => _build(context, videoRowThumbWidth(box.maxWidth, menu: menu)));

  Widget _build(BuildContext context, double thumb) {
    final p = context.pal;
    final line = meta ?? [video.channel.title, if (video.topicName.isNotEmpty) video.topicName, formatDuration(video.durationSec)].join(' · ');
    final row = Semantics(
      button: true,
      label: '${video.title}, ${video.channel.title}, ${formatDuration(video.durationSec)}',
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () {
          onOpen?.call();
          context.push('/watch/${video.id}');
        },
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: thumb,
              child: VideoThumb(video: video, radius: 10, small: true),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    video.title,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, height: 1.35),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    line,
                    maxLines: meta != null ? 2 : 1, // a custom line ("Last watched 2 days ago") may wrap
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: p.muted),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    if (!menu) return row;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: row),
        // 48 px to touch, centered where the 44 px one was.
        Transform.translate(
          offset: const Offset(10, -12),
          child: VideoMenuButton(video: video, showChannel: menuShowsChannel),
        ),
      ],
    );
  }
}

/// Follow / Following pill. Calls the shared follow use-case.
class FollowPill extends ConsumerWidget {
  const FollowPill({super.key, required this.channelId, required this.following, this.title, this.height = 34, this.onChanged, this.dense = false});
  final String channelId;
  final String? title;
  final bool following;
  final double height;

  /// Narrower (no check mark, less padding), for rows that also hold a long name.
  final bool dense;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final on = ref.watch(followControllerProvider.select((s) => s.isFollowing(channelId, fallback: following)));
    void tap() => toggleFollow(context, ref, channelId, !on, title: title, onChanged: onChanged);
    // A full-size touch target around the pill (QA round 4 #21).
    return TapTarget(
      label: on ? 'Following' : 'Follow',
      toggled: on,
      width: false,
      onTap: tap,
      child: Material(
        color: on ? p.raised : p.primaryFill,
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: tap,
          child: SizedBox(
            height: height,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: dense ? 12 : 14),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (on && !dense) ...[Icon(Icons.check_rounded, size: 16, color: p.text), const SizedBox(width: 4)],
                  Text(
                    on ? 'Following' : 'Follow',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: on ? p.text : p.primaryInk),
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

/// Follow or unfollow with an error message on failure.
Future<void> toggleFollow(BuildContext context, WidgetRef ref, String channelId, bool follow, {String? title, ValueChanged<bool>? onChanged}) async {
  try {
    await ref.read(followControllerProvider.notifier).setFollow(channelId, follow, title: title);
    onChanged?.call(follow);
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Couldn't update. Check your connection.")));
    }
  }
}

/// Round bell that mutes / unmutes a followed channel's alerts.
class MuteBellButton extends ConsumerWidget {
  const MuteBellButton({super.key, required this.channel, required this.muted, this.size = 40});
  final ChannelRef channel;
  final bool muted;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final on = ref.watch(followControllerProvider.select((s) => s.isMuted(channel.id, fallback: muted)));
    Future<void> toggle() async {
      try {
        await ref.read(followControllerProvider.notifier).setMuted(channel.id, !on);
        if (context.mounted) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(
              SnackBar(content: Text(!on ? 'Alerts muted for ${channel.title}' : 'Alerts on for ${channel.title}'), duration: const Duration(seconds: 2)),
            );
        }
      } catch (_) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Couldn't update. Check your connection.")));
        }
      }
    }

    // [size] to look at, a full-size touch target around it (QA round 5: 36 px).
    return TapTarget(
      onTap: toggle,
      label: on ? 'Unmute alerts for ${channel.title}' : 'Mute alerts for ${channel.title}',
      toggled: on,
      child: Material(
        color: p.raised,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: toggle,
          child: SizedBox(
            width: size,
            height: size,
            child: Icon(on ? Icons.notifications_off_outlined : Icons.notifications_none_rounded, size: 20, color: on ? p.muted : p.text),
          ),
        ),
      ),
    );
  }
}

/// "Suggest a channel": the learner names a YouTube channel for the team to review.
Future<void> showSuggestChannelSheet(BuildContext context, WidgetRef ref) async {
  final text = await showModalBottomSheet<String>(context: context, isScrollControlled: true, builder: (_) => const _SuggestChannelSheet());
  if (text == null || text.isEmpty) return;
  ref.read(eventsProvider).log('channel_suggest', surface: 'search', props: {'text': text});
  HapticFeedback.lightImpact();
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Thanks! We'll take a look.")));
  }
}

/// The sheet owns its text field's controller: the field is still drawn while the
/// sheet slides away, so the controller must live as long as the sheet does.
class _SuggestChannelSheet extends StatefulWidget {
  const _SuggestChannelSheet();

  @override
  State<_SuggestChannelSheet> createState() => _SuggestChannelSheetState();
}

class _SuggestChannelSheetState extends State<_SuggestChannelSheet> {
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _send() => Navigator.pop(context, _ctrl.text.trim());

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Container(
        decoration: BoxDecoration(
          color: p.bg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + MediaQuery.paddingOf(context).bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Suggest a channel', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
            const SizedBox(height: 6),
            Text('Paste a YouTube channel link or name. We review every suggestion.', style: TextStyle(fontSize: 14, color: p.muted, height: 1.4)),
            const SizedBox(height: 16),
            TextField(
              controller: _ctrl,
              autofocus: true,
              maxLength: 200,
              textInputAction: TextInputAction.send,
              decoration: InputDecoration(
                hintText: 'youtube.com/@channel',
                counterText: '',
                filled: true,
                fillColor: p.surface,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
              ),
              onSubmitted: (_) => _send(),
            ),
            const SizedBox(height: 16),
            ValueListenableBuilder(
              valueListenable: _ctrl,
              builder: (_, v, _) => PrimaryButton(label: 'Send suggestion', height: 52, onPressed: v.text.trim().isEmpty ? null : _send),
            ),
          ],
        ),
      ),
    );
  }
}

/// A channel in search results: avatar, title, topic · videos · levels, Follow.
class ChannelResultCard extends StatelessWidget {
  const ChannelResultCard({super.key, required this.channel, this.onFollowChanged});
  final ChannelSummary channel;
  final ValueChanged<bool>? onFollowChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final meta = [
      if (channel.topicName.isNotEmpty) channel.topicName,
      '${channel.videoCount} video${channel.videoCount == 1 ? '' : 's'}',
      if (channel.levelRange.isNotEmpty) channel.levelRange,
    ].join(' · ');
    void open() => context.push('/channel/${channel.id}');
    return Material(
      color: p.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: open,
        // The channel is its own button for screen readers, beside Follow (QA round 4
        // #12: the row read as a plain group).
        excludeFromSemantics: true,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  button: true,
                  label: '${channel.title}, $meta',
                  hint: 'Open channel',
                  onTap: open,
                  excludeSemantics: true,
                  child: Row(
                    children: [
                      ChannelAvatar(channel: channel.ref, size: 48),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              channel.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              meta,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12, color: p.muted),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FollowPill(channelId: channel.id, title: channel.title, following: channel.following, onChanged: onFollowChanged),
            ],
          ),
        ),
      ),
    );
  }
}

/// Green dot used for "unread" and "new".
class UnreadDot extends StatelessWidget {
  const UnreadDot({super.key, this.visible = true});
  final bool visible;

  @override
  Widget build(BuildContext context) => Container(
    width: 8,
    height: 8,
    decoration: BoxDecoration(color: visible ? StColors.green : Colors.transparent, shape: BoxShape.circle),
  );
}
