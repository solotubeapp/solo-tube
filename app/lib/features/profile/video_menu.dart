import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/models.dart';
import '../../theme/colors.dart';
import 'saved_videos.dart';

/// The "⋮" button of a video row or card: opens [showVideoMenu].
class VideoMenuButton extends StatelessWidget {
  const VideoMenuButton({super.key, required this.video, this.showChannel = true, this.size = 44});
  final VideoCard video;

  /// Offer "Go to channel" (off on that channel's own page).
  final bool showChannel;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: size,
    height: size,
    child: IconButton(
      onPressed: () => showVideoMenu(context, video, showChannel: showChannel),
      icon: Icon(Icons.more_vert_rounded, size: 20, color: context.pal.muted),
      tooltip: 'More options',
      padding: EdgeInsets.zero,
    ),
  );
}

/// Video actions: Save for later / Remove from Saved videos, Go to channel.
Future<void> showVideoMenu(BuildContext context, VideoCard video, {bool showChannel = true}) {
  HapticFeedback.selectionClick();
  return showModalBottomSheet<void>(
    context: context,
    // Above the mini player and the tab bar, like the app's other sheets.
    useRootNavigator: true,
    builder: (ctx) => Consumer(
      builder: (ctx, ref, _) {
        final p = ctx.pal;
        final saved = ref.watch(savedVideosProvider.select((l) => l.any((v) => v.video.id == video.id)));
        return Container(
          decoration: BoxDecoration(
            color: p.surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(top: BorderSide(color: p.border)),
          ),
          padding: EdgeInsets.only(top: 10, bottom: MediaQuery.paddingOf(ctx).bottom),
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 5,
                    decoration: BoxDecoration(color: p.border, borderRadius: BorderRadius.circular(3)),
                  ),
                ),
                const SizedBox(height: 14),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(
                    video.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: p.muted),
                  ),
                ),
                ListTile(
                  leading: Icon(saved ? Icons.bookmark_remove_outlined : Icons.bookmark_add_outlined),
                  title: Text(saved ? 'Remove from Saved videos' : 'Save for later'),
                  onTap: () async {
                    final saves = ref.read(savedVideosProvider.notifier); // the sheet's ref goes with it
                    Navigator.pop(ctx);
                    HapticFeedback.lightImpact();
                    final now = await saves.setSaved(video, !saved);
                    if (!context.mounted) return;
                    final messenger = ScaffoldMessenger.of(context);
                    messenger
                      ..hideCurrentSnackBar()
                      ..showSnackBar(
                        SnackBar(
                          content: Text(now ? 'Saved for later' : 'Removed from Saved videos'),
                          action: now
                              ? SnackBarAction(label: 'View', onPressed: () => context.push('/saved'))
                              : SnackBarAction(label: 'Undo', onPressed: () => saves.setSaved(video, true)),
                        ),
                      );
                  },
                ),
                if (showChannel && video.channel.id.isNotEmpty)
                  ListTile(
                    leading: const Icon(Icons.account_circle_outlined),
                    title: Text('Go to ${video.channel.title.isEmpty ? 'channel' : video.channel.title}', maxLines: 1, overflow: TextOverflow.ellipsis),
                    onTap: () {
                      Navigator.pop(ctx);
                      context.push('/channel/${video.channel.id}');
                    },
                  ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        );
      },
    ),
  );
}
