import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/entitlements.dart';
import '../../core/streak.dart';
import '../../core/words.dart';
import '../../theme/colors.dart';
import '../../widgets/sheets.dart';

/// "Your word list is full": shown when a Free learner saves word number 51.
Future<void> showWordLimitSheet(BuildContext context) {
  HapticFeedback.mediumImpact();
  return showAppSheet<void>(context: context, barrierColor: Colors.black.withValues(alpha: 0.6), builder: (_) => const WordLimitSheet());
}

class WordLimitSheet extends ConsumerWidget {
  const WordLimitSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final words = ref.watch(savedWordsProvider);
    final now = ref.read(clockProvider)();
    final mastered = words.where((w) => bucketOf(w, now) == WordBucket.mastered).length;
    const limit = FreeLimits.savedWords;
    final used = words.length.clamp(0, limit);
    return Container(
      // Opened from the player's word sheet on a tablet: it stays under the
      // subtitle line too (QA round 7 iPad M1).
      constraints: BoxConstraints(maxHeight: SheetRoom.limit(context, MediaQuery.sizeOf(context).height * 0.85)),
      decoration: BoxDecoration(
        color: p.sheet,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(top: BorderSide(color: p.border)),
      ),
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 10, 20, 24 + MediaQuery.paddingOf(context).bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 5,
                decoration: BoxDecoration(color: p.handle, borderRadius: BorderRadius.circular(3)),
              ),
            ),
            const SizedBox(height: 14),
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(16)),
              child: Icon(Icons.library_books_outlined, color: p.accent),
            ),
            const SizedBox(height: 14),
            const Text('Your word list is full', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, height: 1.25, letterSpacing: -0.3)),
            const SizedBox(height: 10),
            Text(
              'Free accounts can keep $limit words. Remove words you no longer need, or go Premium to save as many as you like.',
              style: TextStyle(fontSize: 14, height: 1.5, color: p.muted),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: LinearProgressIndicator(value: used / limit, minHeight: 6, backgroundColor: p.raised, color: p.text),
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  '$used / $limit',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: p.text),
                ),
              ],
            ),
            const SizedBox(height: 18),
            _Option(
              icon: Icons.workspace_premium_outlined,
              title: 'Try Premium free for 7 days',
              subtitle: 'Unlimited words with video clip flashcards',
              highlighted: true,
              onTap: () {
                Navigator.of(context).pop();
                showPremium(context, feature: 'Unlimited saved words');
              },
            ),
            const SizedBox(height: 8),
            _Option(
              icon: Icons.check_rounded,
              iconColor: p.accent,
              title: 'Remove mastered words',
              subtitle: mastered == 0 ? 'No mastered words yet' : '$mastered mastered word${mastered == 1 ? '' : 's'} can be cleared',
              onTap: mastered == 0
                  ? null
                  : () async {
                      final n = await ref.read(savedWordsProvider.notifier).removeMastered();
                      if (!context.mounted) return;
                      final messenger = ScaffoldMessenger.maybeOf(context);
                      Navigator.of(context).pop();
                      messenger?.showSnackBar(SnackBar(content: Text('Removed $n mastered word${n == 1 ? '' : 's'}')));
                    },
            ),
            // Always a way to free a place, mastered words or not.
            const SizedBox(height: 8),
            _Option(
              key: const ValueKey('word-limit-manage'),
              icon: Icons.delete_sweep_outlined,
              title: 'Remove words yourself',
              subtitle: 'Open My words and swipe a word left to remove it',
              onTap: () {
                final router = GoRouter.maybeOf(context);
                Navigator.of(context).pop();
                router?.go('/words');
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _Option extends StatelessWidget {
  const _Option({super.key, required this.icon, required this.title, required this.subtitle, required this.onTap, this.highlighted = false, this.iconColor});
  final IconData icon;
  final Color? iconColor;
  final String title, subtitle;
  final VoidCallback? onTap;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final bg = highlighted ? p.primaryFill : p.raised;
    final fg = highlighted ? p.primaryInk : p.text;
    final sub = highlighted ? (p.isDark ? const Color(0xFF4A4A4A) : const Color(0xFFD0D0D0)) : p.muted;
    return Opacity(
      opacity: onTap == null ? 0.5 : 1,
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: highlighted ? (p.isDark ? const Color(0xFFE6E6E6) : const Color(0xFF424242)) : p.surface,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(icon, size: 22, color: iconColor ?? (highlighted ? (p.isDark ? StColors.bg : StColors.lBg) : p.muted)),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: fg),
                      ),
                      const SizedBox(height: 2),
                      Text(subtitle, style: TextStyle(fontSize: 12, height: 1.4, color: sub)),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right_rounded, color: sub),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
