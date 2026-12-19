import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/level.dart';
import '../models/models.dart';
import '../theme/colors.dart';

String formatDuration(num seconds) {
  final s = seconds.round();
  final h = s ~/ 3600, m = (s % 3600) ~/ 60, sec = s % 60;
  final ss = sec.toString().padLeft(2, '0');
  return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$ss' : '$m:$ss';
}

/// White pill used for the main action of a screen.
class PrimaryButton extends StatelessWidget {
  const PrimaryButton({super.key, required this.label, required this.onPressed, this.height = 56, this.icon, this.loading = false});
  final String label;
  final VoidCallback? onPressed;
  final double height;
  final Widget? icon;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final enabled = onPressed != null && !loading;
    return SizedBox(
      height: height,
      width: double.infinity,
      child: FilledButton(
        onPressed: enabled
            ? () {
                HapticFeedback.lightImpact();
                onPressed!();
              }
            : null,
        style: FilledButton.styleFrom(
          backgroundColor: p.primaryFill,
          foregroundColor: p.primaryInk,
          disabledBackgroundColor: p.raised,
          disabledForegroundColor: p.muted,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, fontFamily: 'Inter'),
        ),
        child: loading
            ? SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4, color: p.muted))
            : Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (icon != null) ...[icon!, const SizedBox(width: 10)],
                  // A long label (Vietnamese at large text on a narrow phone) shrinks to fit.
                  Flexible(child: FittedBox(fit: BoxFit.scaleDown, child: Text(label, maxLines: 1))),
                ],
              ),
      ),
    );
  }
}

/// Outlined grey button (secondary actions, sign-in providers).
class SecondaryButton extends StatelessWidget {
  const SecondaryButton({super.key, required this.label, required this.onPressed, this.icon, this.height = 54});
  final String label;
  final VoidCallback? onPressed;
  final Widget? icon;
  final double height;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return SizedBox(
      height: height,
      width: double.infinity,
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          backgroundColor: p.surface,
          foregroundColor: p.text,
          side: BorderSide(color: p.border),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, fontFamily: 'Inter'),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null) ...[icon!, const SizedBox(width: 10)],
            Text(label),
          ],
        ),
      ),
    );
  }
}

/// Back arrow + step progress used across onboarding.
class StepHeader extends StatelessWidget {
  const StepHeader({super.key, required this.step, this.total = 2, this.onBack, this.label, this.backTooltip = 'Back'});
  final int step, total;
  final VoidCallback? onBack;

  /// "1 of 2" (onboarding passes it in the learner's language).
  final String? label;
  final String backTooltip;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Row(
      children: [
        Transform.translate(
          offset: const Offset(-10, 0),
          child: IconButton(
            onPressed: onBack ?? () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
            tooltip: backTooltip,
          ),
        ),
        Expanded(
          child: Row(
            children: [
              for (var i = 0; i < total; i++) ...[
                if (i > 0) const SizedBox(width: 6),
                Expanded(
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 250),
                    height: 4,
                    decoration: BoxDecoration(borderRadius: BorderRadius.circular(2), color: i < step ? StColors.green : p.border),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(width: 12),
        Text(
          label ?? '$step of $total',
          style: TextStyle(fontSize: 13, color: p.muted, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }
}

class ScreenTitle extends StatelessWidget {
  const ScreenTitle(this.title, {super.key, this.subtitle});
  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(title, style: const TextStyle(fontSize: 28, height: 1.2, fontWeight: FontWeight.w800, letterSpacing: -0.6)),
      if (subtitle != null) ...[const SizedBox(height: 10), Text(subtitle!, style: TextStyle(fontSize: 15, height: 1.5, color: context.pal.muted))],
    ],
  );
}

/// "B1 · Just right" badge over thumbnails (green on black, both themes).
class LevelBadge extends StatelessWidget {
  const LevelBadge({super.key, required this.videoLevel, this.userLevel, this.small = false});
  final double videoLevel;
  final double? userLevel;
  final bool small;

  /// Dark enough that the green label reads at ≥ 4.5:1 over any thumbnail, even a
  /// white one (0.7 gave 4.2:1 on the light theme's placeholder).
  static const backdrop = Color(0xCC000000);

  @override
  Widget build(BuildContext context) {
    final text = userLevel == null ? cefrOf(videoLevel) : '${cefrOf(videoLevel)} · ${fitLabel(videoLevel, userLevel!)}';
    return Container(
      padding: EdgeInsets.symmetric(horizontal: small ? 6 : 8, vertical: small ? 2 : 3),
      decoration: BoxDecoration(color: backdrop, borderRadius: BorderRadius.circular(small ? 5 : 6)),
      child: Text(
        text,
        style: TextStyle(fontSize: small ? 11 : 12, fontWeight: FontWeight.w800, color: StColors.green),
      ),
    );
  }
}

class VideoThumb extends StatelessWidget {
  const VideoThumb({super.key, required this.video, this.userLevel, this.radius = 14, this.small = false, this.showProgress = true});
  final VideoCard video;
  final double? userLevel;
  final double radius;
  final bool small, showProgress;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final frac = video.durationSec > 0 ? (video.positionSec / video.durationSec).clamp(0.0, 1.0) : 0.0;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: AspectRatio(
        aspectRatio: 16 / 9,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ThumbImage(videoId: video.id, url: video.thumbnailUrl, background: p.surface, errorIconColor: p.muted),
            Positioned(
              left: small ? 6 : 10,
              top: small ? 6 : 10,
              child: LevelBadge(videoLevel: video.level, userLevel: small ? null : userLevel, small: small),
            ),
            if (showProgress && frac > 0.02)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: FractionallySizedBox(
                    widthFactor: frac,
                    child: Container(height: 3, color: StColors.green),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class ChannelAvatar extends StatelessWidget {
  const ChannelAvatar({super.key, required this.channel, this.size = 34});
  final ChannelRef channel;
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final initial = channel.title.isEmpty ? '?' : channel.title.characters.first.toUpperCase();
    final fallback = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: p.raised, shape: BoxShape.circle),
      child: Text(
        initial,
        style: TextStyle(fontSize: size * 0.42, fontWeight: FontWeight.w700, color: p.text),
      ),
    );
    if (channel.thumbnailUrl.isEmpty) return fallback;
    return ClipOval(
      child: CachedNetworkImage(
        imageUrl: channel.thumbnailUrl,
        width: size,
        height: size,
        fit: BoxFit.cover,
        placeholder: (_, _) => fallback,
        errorWidget: (_, _, _) => fallback,
      ),
    );
  }
}

/// Friendly empty / error block with an optional action.
class MessageView extends StatelessWidget {
  const MessageView({super.key, required this.icon, required this.title, this.body, this.action, this.onAction});
  final IconData icon;
  final String title;
  final String? body, action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(20)),
              child: Icon(icon, color: p.muted, size: 30),
            ),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
            if (body != null) ...[
              const SizedBox(height: 8),
              Text(
                body!,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14, height: 1.5, color: p.muted),
              ),
            ],
            if (action != null) ...[
              const SizedBox(height: 20),
              SizedBox(
                width: 200,
                child: PrimaryButton(label: action!, onPressed: onAction, height: 48),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// A video thumbnail at the sharpest size YouTube has (the API's maxres/standard URL
/// from the catalog), decoded at the size it is drawn so big files cost no extra
/// memory. Falls back to hqdefault, which every video has, if the URL fails.
class ThumbImage extends StatefulWidget {
  const ThumbImage({super.key, required this.videoId, required this.url, this.background = Colors.black, this.errorIconColor});
  final String videoId, url;
  final Color background;
  final Color? errorIconColor;

  static String fallbackUrl(String videoId) => 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg';

  @override
  State<ThumbImage> createState() => _ThumbImageState();
}

class _ThumbImageState extends State<ThumbImage> {
  bool _fallback = false;

  @override
  void didUpdateWidget(ThumbImage old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url || old.videoId != widget.videoId) _fallback = false;
  }

  @override
  Widget build(BuildContext context) {
    final primary = widget.url.isEmpty ? ThumbImage.fallbackUrl(widget.videoId) : widget.url;
    final url = _fallback ? ThumbImage.fallbackUrl(widget.videoId) : primary;
    final canFallBack = !_fallback && url != ThumbImage.fallbackUrl(widget.videoId);
    return LayoutBuilder(
      builder: (context, c) {
        final dpr = MediaQuery.devicePixelRatioOf(context);
        final w = c.maxWidth.isFinite ? (c.maxWidth * dpr).round() : null;
        return CachedNetworkImage(
          key: ValueKey(url),
          imageUrl: url,
          fit: BoxFit.cover,
          memCacheWidth: w,
          fadeInDuration: const Duration(milliseconds: 150),
          placeholder: (_, _) => ColoredBox(color: widget.background),
          errorWidget: (_, _, _) {
            if (canFallBack) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) setState(() => _fallback = true);
              });
            }
            return ColoredBox(
              color: widget.background,
              child: canFallBack || widget.errorIconColor == null ? null : Icon(Icons.image_not_supported_outlined, color: widget.errorIconColor),
            );
          },
        );
      },
    );
  }
}

/// Semantics of a choice control (level, topic, tab, filter chip): exposed as a
/// radio button ([multiple] false: one of a group) or a checkbox ([multiple] true),
/// so screen readers announce whether it is chosen (`aria-checked` on the web; a
/// plain `selected` only becomes `aria-current` there).
class ChoiceSemantics extends StatelessWidget {
  const ChoiceSemantics({super.key, required this.selected, required this.child, this.multiple = false, this.label, this.onTap});
  final bool selected, multiple;
  final String? label;

  /// The tap, when [child]'s own semantics are left out (a Material chip that would
  /// describe itself as a checkbox).
  final VoidCallback? onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    checked: selected,
    selected: selected,
    inMutuallyExclusiveGroup: !multiple,
    label: label,
    onTap: onTap,
    child: child,
  );
}

/// The spinner that ends a paged list while more pages wait. It asks for the next
/// page ([onShown]) once it is built near the screen, so a first page too short to
/// scroll (no scroll notification) still loads the rest.
class LoadMoreRow extends StatefulWidget {
  const LoadMoreRow({super.key, required this.onShown});
  final VoidCallback onShown;

  @override
  State<LoadMoreRow> createState() => _LoadMoreRowState();
}

class _LoadMoreRowState extends State<LoadMoreRow> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onShown();
    });
  }

  @override
  Widget build(BuildContext context) => const Padding(
    padding: EdgeInsets.all(16),
    child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
  );
}
