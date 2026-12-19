import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/providers.dart';
import '../../models/models.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../profile/video_menu.dart';

class VideoCardTile extends ConsumerWidget {
  const VideoCardTile({super.key, required this.video, this.onOpen, this.titleLines = 2});
  final VideoCard video;
  final VoidCallback? onOpen;

  /// Lines the title may take before "…": the narrower cards of the tablet grid
  /// allow three (QA round 7 iPad L1).
  final int titleLines;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final level = ref.watch(profileProvider.select((s) => s.level));
    return Semantics(
      button: true,
      label: '${video.title}, ${video.channel.title}, ${formatDuration(video.durationSec)}',
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () {
          onOpen?.call();
          context.push('/watch/${video.id}');
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            VideoThumb(video: video, userLevel: level),
            const SizedBox(height: 10),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ChannelAvatar(channel: video.channel),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          video.title,
                          maxLines: titleLines,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, height: 1.35),
                        ),
                        const SizedBox(height: 4),
                        LayoutBuilder(
                          builder: (context, c) {
                            final style = DefaultTextStyle.of(context).style.merge(TextStyle(fontSize: 13, color: p.muted));
                            return Text(
                              cardMeta(video, maxWidth: c.maxWidth, style: style, scaler: MediaQuery.textScalerOf(context)),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: style,
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                  // Wave 2 (Profile): Save for later, Go to channel.
                  // 48 px to touch (QA round 5: 40), centered where the 40 px one was.
                  Transform.translate(
                    offset: const Offset(14, -12),
                    child: VideoMenuButton(video: video),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Docked "Continue watching" bar above the bottom navigation.
class ContinueBar extends StatelessWidget {
  const ContinueBar({super.key, required this.video});
  final VideoCard video;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final left = (video.durationSec - video.positionSec).clamp(0, video.durationSec);
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
      child: Material(
        color: p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: p.border),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => context.push('/watch/${video.id}'),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 12, 8),
            child: Row(
              children: [
                SizedBox(width: 72, child: VideoThumb(video: video, radius: 8, small: true)),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        video.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, height: 1.3),
                      ),
                      const SizedBox(height: 2),
                      Text('Continue watching · ${formatDuration(left)} left', style: TextStyle(fontSize: 12, color: p.muted)),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(color: p.text, shape: BoxShape.circle),
                  child: Icon(Icons.play_arrow_rounded, size: 20, color: p.bg),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The line under a card's title: channel · topic · duration. When that doesn't fit
/// [maxWidth], the topic is left out so the channel and the duration stay whole
/// ("Veritasium · Science & Explaine…", QA round 7 iPad L1).
@visibleForTesting
String cardMeta(VideoCard video, {required double maxWidth, required TextStyle style, TextScaler scaler = TextScaler.noScaling}) {
  String line(bool topic) => [video.channel.title, if (topic && video.topicName.isNotEmpty) video.topicName, formatDuration(video.durationSec)].join(' · ');
  final full = line(true);
  if (video.topicName.isEmpty || !maxWidth.isFinite) return full;
  final painter = TextPainter(text: TextSpan(text: full, style: style), textDirection: TextDirection.ltr, textScaler: scaler, maxLines: 1)..layout();
  final fits = painter.width <= maxWidth;
  painter.dispose();
  return fits ? full : line(false);
}
