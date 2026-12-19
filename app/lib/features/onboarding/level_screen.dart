import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/providers.dart';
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
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const StepHeader(step: 2),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.only(top: 24, bottom: 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const ScreenTitle(
                        'How good is your English?',
                        subtitle: "Rate yourself from 1 to 10. No test needed: we'll fine-tune it as you watch.",
                      ),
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
                            'Beginner',
                            style: TextStyle(fontSize: 12, color: p.muted, fontWeight: FontWeight.w500),
                          ),
                          Text(
                            'Fluent',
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
                                      style: const TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w800,
                                        color: StColors.green,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Flexible(
                                    child: Text(
                                      'Level $level · ${info.title}',
                                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              Text(info.desc, style: TextStyle(fontSize: 14, height: 1.5, color: p.text2)),
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 12),
                                child: Divider(height: 1, color: p.border),
                              ),
                              Text(
                                "You'll start with videos like",
                                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: p.muted),
                              ),
                              const SizedBox(height: 4),
                              Text(info.sample, style: const TextStyle(fontSize: 14, height: 1.45)),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              PrimaryButton(label: 'Continue', onPressed: () => context.push('/onboarding/topics')),
            ],
          ),
        ),
      ),
    );
  }
}

class _LevelButton extends StatelessWidget {
  const _LevelButton({required this.n, required this.current, required this.onTap});
  final int n, current;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final on = n == current;
    final below = n < current;
    return Semantics(
      button: true,
      selected: on,
      label: 'Level $n',
      child: Material(
        color: on ? p.text : (below ? p.raised : p.surface),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: on ? p.text : (below ? const Color(0xFF474747) : p.border), width: 1.5),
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
