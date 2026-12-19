import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/appearance.dart';
import '../../theme/colors.dart';
import '../../widgets/tap_target.dart';

/// Settings > App > Appearance: a System / Light / Dark segmented control under the
/// row title (design: Settings, "APP" section).
class AppearanceTile extends ConsumerWidget {
  const AppearanceTile({super.key});

  static const _options = [(ThemeMode.system, 'System'), (ThemeMode.light, 'Light'), (ThemeMode.dark, 'Dark')];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final mode = ref.watch(themeModeProvider);
    // The track is 34 px to look at; each segment answers taps over [minTapTarget]
    // (QA round 4 #21: 28 px segments), the spacing around it giving up the extra.
    final overhang = (minTapTarget(context) - 34) / 2;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 14, 16, 14 - overhang),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Same type as the ListTile titles of the other settings rows.
          Text('Appearance', style: Theme.of(context).textTheme.bodyLarge),
          SizedBox(height: 12 - overhang),
          Semantics(
            container: true,
            label: 'Appearance',
            child: SizedBox(
              height: 34 + 2 * overhang,
              child: Stack(
                children: [
                  Positioned.fill(
                    top: overhang,
                    bottom: overhang,
                    child: DecoratedBox(
                      decoration: BoxDecoration(color: p.isDark ? p.bg : p.raised, borderRadius: BorderRadius.circular(11)),
                    ),
                  ),
                  Positioned.fill(
                    left: 3,
                    right: 3,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final (m, label) in _options)
                          Expanded(
                            child: _Segment(
                              label: label,
                              selected: m == mode,
                              inset: overhang + 3,
                              onTap: () {
                                HapticFeedback.selectionClick();
                                ref.read(themeModeProvider.notifier).set(m);
                              },
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Segment extends StatelessWidget {
  const _Segment({required this.label, required this.selected, required this.onTap, required this.inset});
  final String label;
  final bool selected;
  final VoidCallback onTap;

  /// Space above and below the drawn segment that still answers taps.
  final double inset;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Semantics(
      button: true,
      selected: selected,
      inMutuallyExclusiveGroup: true,
      excludeSemantics: true,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: inset),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            alignment: Alignment.center,
            decoration: BoxDecoration(color: selected ? p.primaryFill : Colors.transparent, borderRadius: BorderRadius.circular(9)),
            child: Text(
              label,
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: selected ? p.primaryInk : p.muted),
            ),
          ),
        ),
      ),
    );
  }
}
