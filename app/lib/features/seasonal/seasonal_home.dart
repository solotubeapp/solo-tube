import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/colors.dart';
import '../../theme/seasonal.dart';
import '../../theme/seasonal_art.dart';
import 'seasonal_controller.dart';
import 'seasonal_effects.dart';

/// Home's seasonal layer (design HomeTet): the pack's corner art behind the header
/// and, when allowed, its light effect over the top of the screen. Draws nothing
/// outside a season. Never takes taps.
class SeasonalHomeDecoration extends ConsumerWidget {
  const SeasonalHomeDecoration({super.key, this.effectHeight = 230, this.keepClear = const []});

  /// How far down the effect reaches (it fades out before that).
  final double effectHeight;

  /// Header widgets the effect's particles stay off (the logo, the tab chips).
  final List<GlobalKey> keepClear;

  /// Where Home's header puts the Notifications bell (padding 16 + half its 48 px
  /// button from the right; 10 px under the safe area, centred in a 48 px row).
  static const bellFromRight = 16.0 + 24, bellFromTop = 10.0 + 24;

  /// Top of the art box: it hangs from the status bar (design HomeTet); without one
  /// (a browser) it moves up so it stays above the header.
  static double artTop(double safeTop) => math.min(0, safeTop - 34);

  /// Centre of the bell in the art box, where the art keeps clear.
  static Offset bellInArt(double safeTop) => Offset(SeasonalArtPainter.size.width - bellFromRight, safeTop + bellFromTop - artTop(safeTop));

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pack = ref.watch(activeSeasonProvider);
    if (pack == null) return const SizedBox.shrink();
    final b = Theme.of(context).brightness;
    final effects = ref.watch(seasonalEffectsOnProvider) && !MediaQuery.disableAnimationsOf(context);
    final safeTop = MediaQuery.paddingOf(context).top;
    return IgnorePointer(
      child: Stack(
        children: [
          Positioned(
            top: artTop(safeTop),
            right: 0,
            width: SeasonalArtPainter.size.width,
            height: SeasonalArtPainter.size.height,
            child: RepaintBoundary(
              child: CustomPaint(
                key: ValueKey('season-art-${pack.id}'),
                painter: SeasonalArtPainter(packId: pack.id, brightness: b, clear: bellInArt(safeTop)),
              ),
            ),
          ),
          if (effects)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: effectHeight + safeTop,
              child: SeasonalEffectLayer(key: ValueKey('season-fx-${pack.id}'), effect: pack.effect, brightness: b, keepClear: keepClear),
            ),
        ],
      ),
    );
  }
}

/// The themed playlist row at the top of For You ("Tết playlist · 12 videos").
class SeasonalPlaylistBanner extends ConsumerWidget {
  const SeasonalPlaylistBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pack = ref.watch(activeSeasonProvider);
    if (pack == null || !pack.hasPlaylist) return const SizedBox.shrink();
    return SeasonalBannerCard(pack: pack, onTap: () => context.push('/season/${pack.id}'));
  }
}

/// The banner card itself (also the header of the playlist screen).
class SeasonalBannerCard extends StatelessWidget {
  const SeasonalBannerCard({super.key, required this.pack, this.onTap, this.showCount = true});
  final SeasonalPack pack;
  final VoidCallback? onTap;
  final bool showCount;

  @override
  Widget build(BuildContext context) {
    final c = pack.colors(Theme.of(context).brightness);
    final n = pack.videoCount;
    final sub = [if (pack.playlistSubtitle.isNotEmpty) pack.playlistSubtitle, if (showCount && n > 0) '$n ${n == 1 ? 'video' : 'videos'}'].join(' · ');
    final radius = BorderRadius.circular(16);
    return Semantics(
      button: onTap != null,
      label: '${pack.playlistTitle}. $sub',
      excludeSemantics: true,
      child: Material(
        type: MaterialType.transparency,
        child: Ink(
          decoration: BoxDecoration(
            borderRadius: radius,
            gradient: LinearGradient(begin: const Alignment(-1, -0.4), end: const Alignment(1, 0.4), colors: [c.bannerFrom, c.bannerTo]),
            border: Border.all(color: c.bannerBorder),
          ),
          child: InkWell(
            borderRadius: radius,
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              child: Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(color: c.badgeFill, borderRadius: BorderRadius.circular(12)),
                    child: CustomPaint(
                      painter: SeasonalEmblemPainter(packId: pack.id, color: c.badgeInk, fill: c.badgeFill),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          pack.playlistTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: c.bannerTitle),
                        ),
                        if (sub.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            sub,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12, height: 1.35, color: c.bannerBody),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (onTap != null) ...[const SizedBox(width: 8), Icon(Icons.chevron_right_rounded, color: c.bannerTitle, size: 22)],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Settings > App: "Seasonal themes" and "Effects".
class SeasonalSettingsTiles extends ConsumerWidget {
  const SeasonalSettingsTiles({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final prefs = ref.watch(seasonalPrefsProvider);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final n = ref.read(seasonalPrefsProvider.notifier);
    return Column(
      children: [
        SwitchListTile(
          secondary: const Icon(Icons.celebration_outlined),
          title: const Text('Seasonal themes'),
          subtitle: Text('Holiday art and colors on Home for Tết, Trung thu, Noel and more', style: TextStyle(color: p.muted)),
          value: prefs.themes,
          onChanged: n.setThemes,
        ),
        Divider(height: 1, color: p.border, indent: 16),
        SwitchListTile(
          secondary: const Icon(Icons.auto_awesome_motion_outlined),
          title: const Text('Effects'),
          subtitle: Text(
            reduceMotion ? 'Off while your device reduces motion' : 'Falling snow, blossoms and other small animations',
            style: TextStyle(color: p.muted),
          ),
          value: prefs.effects && prefs.themes && !reduceMotion,
          onChanged: prefs.themes && !reduceMotion ? n.setEffects : null,
        ),
      ],
    );
  }
}
