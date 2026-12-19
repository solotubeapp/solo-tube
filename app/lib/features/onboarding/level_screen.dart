import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/providers.dart';
import '../../l10n/onboarding_strings.dart';
import '../../models/level.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';

class LevelScreen extends ConsumerWidget {
  const LevelScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final level = ref.watch(profileProvider).level.round().clamp(1, 10);
    final info = LevelInfo.of(level);
    final s = ref.watch(onboardingStringsProvider);
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              StepHeader(step: 1, total: 2, label: s.stepOf(1, 2), backTooltip: s.back),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.only(top: 24, bottom: 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ScreenTitle(s.levelTitle, subtitle: s.levelSubtitle),
                      const SizedBox(height: 28),
                      GridView.count(
                        crossAxisCount: 5,
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        mainAxisSpacing: 10,
                        crossAxisSpacing: 10,
                        childAspectRatio: 1.05,
                        children: [
                          for (var n = 1; n <= 10; n++)
                            _LevelButton(
                              n: n,
                              current: level,
                              label: s.levelButton(n),
                              onTap: () {
                                HapticFeedback.selectionClick();
                                ref.read(profileProvider.notifier).setLevel(n.toDouble());
                              },
                            ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            s.levelLow,
                            style: TextStyle(fontSize: 12, color: p.muted, fontWeight: FontWeight.w500),
                          ),
                          Text(
                            s.levelHigh,
                            style: TextStyle(fontSize: 12, color: p.muted, fontWeight: FontWeight.w500),
                          ),
                        ],
                      ),
                      const SizedBox(height: 24),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 180),
                        child: Container(
                          key: ValueKey(level),
                          padding: const EdgeInsets.all(18),
                          decoration: BoxDecoration(
                            color: p.surface,
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(color: p.border),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                    decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(8)),
                                    child: Text(
                                      info.cefr,
                                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: p.accent),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Flexible(
                                    child: Text(s.levelHeading(level), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              Text(s.levelDesc(level), style: TextStyle(fontSize: 14, height: 1.5, color: p.text2)),
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 12),
                                child: Divider(height: 1, color: p.border),
                              ),
                              Text(
                                s.levelSuits,
                                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.muted),
                              ),
                              const SizedBox(height: 4),
                              Text(s.levelSample(level), style: const TextStyle(fontSize: 14, height: 1.45)),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              PrimaryButton(label: s.continueLabel, onPressed: () => context.push('/onboarding/topics')),
            ],
          ),
        ),
      ),
    );
  }
}

class _LevelButton extends StatelessWidget {
  const _LevelButton({required this.n, required this.current, required this.label, required this.onTap});
  final int n, current;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final on = n == current;
    final below = n < current;
    return ChoiceSemantics(
      selected: on,
      label: label,
      child: Material(
        color: on ? p.text : (below ? p.raised : p.surface),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: on ? p.text : (below ? (p.isDark ? const Color(0xFF474747) : const Color(0xFFBDBDBD)) : p.border), width: 1.5),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Center(
            child: Text(
              '$n',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: on ? p.bg : p.text2),
            ),
          ),
        ),
      ),
    );
  }
}
