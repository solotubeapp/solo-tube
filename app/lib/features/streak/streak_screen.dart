import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/streak.dart';
import '../../core/words.dart';
import '../../theme/colors.dart';
import '../share/share_card.dart';
import '../share/share_screen.dart';
import '../../widgets/nav.dart';

const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

/// Route /streak: current and best streak and this month's calendar.
class StreakScreen extends ConsumerStatefulWidget {
  const StreakScreen({super.key});

  @override
  ConsumerState<StreakScreen> createState() => _StreakScreenState();
}

class _StreakScreenState extends ConsumerState<StreakScreen> {
  @override
  void initState() {
    super.initState();
    Future.microtask(() => mounted ? ref.read(streakProvider.notifier).sync() : null);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final dark = p.isDark;
    final now = ref.watch(minuteClockProvider);
    final st = ref.watch(streakProvider);
    final s = st.at(now);
    final inMonth = st.activeDaysInMonth(now.year, now.month);
    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 10, 8, 0), // same inset as every page header
              child: Row(
                children: [
                  IconButton(
                    onPressed: () => popOrGo(context, '/profile'),
                    icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
                    tooltip: 'Back',
                  ),
                  const Text('Your streak', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                ],
              ),
            ),
            Expanded(
              // The content scrolls; the main action stays pinned under it, so it is
              // in view without scrolling on every phone (iPhone SE included).
              child: CustomScrollView(
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
                    sliver: SliverList.list(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(24),
                          decoration: BoxDecoration(color: dark ? const Color(0xFF2A1F0E) : const Color(0xFFFFF4DC), borderRadius: BorderRadius.circular(22)),
                          child: Column(
                            children: [
                              Icon(Icons.local_fire_department_outlined, size: 44, color: dark ? StColors.gold : const Color(0xFFB7791F)),
                              const SizedBox(height: 6),
                              Text(
                                '${s.current}',
                                key: const ValueKey('streak-count'),
                                style: const TextStyle(fontSize: 44, height: 1, fontWeight: FontWeight.w800),
                              ),
                              const SizedBox(height: 6),
                              const Text('day streak', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                              const SizedBox(height: 10),
                              Text(
                                s.todayActive || s.current == 0
                                    ? 'Watch a video or review your words each day to keep it going.'
                                    : 'Watch a video or review your words today to keep it going.',
                                textAlign: TextAlign.center,
                                style: TextStyle(fontSize: 13, height: 1.45, color: dark ? const Color(0xFFE8C9A0) : const Color(0xFF8A6A00)),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            _Tile(label: 'Best streak', value: '${s.best} ${s.best == 1 ? 'day' : 'days'}'),
                            const SizedBox(width: 10),
                            _Tile(label: 'This month', value: '$inMonth of ${now.day} days'),
                          ],
                        ),
                        const SizedBox(height: 16),
                        MonthCalendar(now: now, active: st.days),
                        // Wave 3: detailed stats (Premium; Free sees a teaser).
                        const SizedBox(height: 12),
                        Material(
                          color: p.surface,
                          borderRadius: BorderRadius.circular(16),
                          child: ListTile(
                            key: const ValueKey('streak-stats'),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                            leading: Icon(Icons.insights_rounded, color: p.accent),
                            title: const Text('Detailed stats', style: TextStyle(fontWeight: FontWeight.w700)),
                            subtitle: Text('Minutes per day, words learned, review accuracy', style: TextStyle(fontSize: 12, color: p.muted)),
                            trailing: Icon(Icons.chevron_right_rounded, color: p.muted),
                            onTap: () => context.push('/stats'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            DecoratedBox(
              decoration: BoxDecoration(border: Border(top: BorderSide(color: p.border.withValues(alpha: 0.6)))),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                child: Builder(
                  // Nothing to brag about at 0 days: the action starts a streak instead.
                  builder: (context) => s.current > 0
                      ? _BottomAction(
                          key: const ValueKey('streak-action'),
                          icon: Icons.ios_share_rounded,
                          label: 'Share my streak',
                          onPressed: () => _share(context, s.current, s.best),
                        )
                      : _BottomAction(
                          key: const ValueKey('streak-action'),
                          icon: Icons.play_arrow_rounded,
                          label: 'Watch a video',
                          onPressed: () => context.go('/home'),
                        ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// "Share my streak": the streak story card (wave 3) with its link and QR code.
  Future<void> _share(BuildContext context, int days, int best) =>
      showShareCard(context, StreakCardData(days: days, best: best, tzOffsetMinutes: DateTime.now().timeZoneOffset.inMinutes));
}

class _BottomAction extends StatelessWidget {
  const _BottomAction({super.key, required this.icon, required this.label, required this.onPressed});
  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return SizedBox(
      height: 54,
      width: double.infinity,
      child: OutlinedButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 20),
        label: Text(label),
        style: OutlinedButton.styleFrom(
          backgroundColor: p.surface,
          foregroundColor: p.text,
          side: BorderSide(color: p.border),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, fontFamily: 'Inter'),
        ),
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({required this.label, required this.value});
  final String label, value;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(14)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: TextStyle(fontSize: 12, color: p.muted)),
            const SizedBox(height: 4),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(value, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
            ),
          ],
        ),
      ),
    );
  }
}

/// This month's days in rows of seven; active days in gold, today outlined, with a
/// legend.
class MonthCalendar extends StatelessWidget {
  const MonthCalendar({super.key, required this.now, required this.active});
  final DateTime now;
  final Set<String> active;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final dark = p.isDark;
    final daysInMonth = DateTime(now.year, now.month + 1, 0).day;
    final activeBg = dark ? const Color(0xFF4A3315) : const Color(0xFFFBE3B0);
    final activeFg = dark ? StColors.gold : const Color(0xFF7A5200);
    Widget cell(int d) {
      final key = dayKey(DateTime(now.year, now.month, d));
      final on = active.contains(key);
      final today = d == now.day;
      final future = d > now.day;
      return Expanded(
        child: Semantics(
          label: '${_months[now.month - 1]} $d${on ? ', active' : ''}${today ? ', today' : ''}',
          excludeSemantics: true,
          child: Container(
            height: 38,
            margin: const EdgeInsets.symmetric(horizontal: 3),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: on ? activeBg : p.raised,
              borderRadius: BorderRadius.circular(10),
              border: today ? Border.all(color: dark ? StColors.gold : activeFg, width: 2) : null,
            ),
            child: Text(
              '$d',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: on ? activeFg : (future ? p.muted.withValues(alpha: dark ? 0.6 : 0.8) : p.muted)),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(13, 16, 13, 16),
      decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(16)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 3, bottom: 12),
            child: Text(_months[now.month - 1], style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          ),
          // The whole month (review #20: it used to stop at today's week).
          for (var row = 0; row * 7 < daysInMonth; row++)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  for (var i = 0; i < 7; i++)
                    if (row * 7 + i + 1 <= daysInMonth) cell(row * 7 + i + 1) else const Expanded(child: SizedBox(height: 38)),
                ],
              ),
            ),
          // What the colors mean.
          Padding(
            padding: const EdgeInsets.fromLTRB(3, 6, 3, 0),
            child: ExcludeSemantics(
              child: Wrap(
                spacing: 16,
                runSpacing: 6,
                children: [
                  _LegendItem(
                    key: const ValueKey('legend-active'),
                    swatch: BoxDecoration(color: activeBg, borderRadius: BorderRadius.circular(4)),
                    label: 'Learned that day',
                  ),
                  _LegendItem(
                    key: const ValueKey('legend-today'),
                    swatch: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(4), border: Border.all(color: dark ? StColors.gold : activeFg, width: 2)),
                    label: 'Today',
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

class _LegendItem extends StatelessWidget {
  const _LegendItem({super.key, required this.swatch, required this.label});
  final BoxDecoration swatch;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(width: 14, height: 14, decoration: swatch),
      const SizedBox(width: 6),
      Text(label, style: TextStyle(fontSize: 12, color: context.pal.muted)),
    ],
  );
}

/// Streak + saved words tiles at the top of Profile.
class ProfileStatsRow extends ConsumerWidget {
  const ProfileStatsRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final now = ref.watch(minuteClockProvider);
    final streak = ref.watch(streakProvider).at(now).current;
    final saved = ref.watch(savedWordsProvider).length;
    Widget tile({required IconData icon, required Color color, required String value, required String label, required VoidCallback onTap}) => Expanded(
      child: Material(
        color: p.surface,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, size: 18, color: color),
                const SizedBox(height: 8),
                Text(value, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                const SizedBox(height: 2),
                Text(label, style: TextStyle(fontSize: 12, color: p.muted)),
              ],
            ),
          ),
        ),
      ),
    );
    return Row(
      children: [
        tile(
          icon: Icons.local_fire_department_outlined,
          color: p.isDark ? StColors.gold : const Color(0xFFB7791F),
          value: '$streak ${streak == 1 ? 'day' : 'days'}',
          label: 'Streak',
          onTap: () => context.push('/streak'),
        ),
        const SizedBox(width: 8),
        tile(icon: Icons.library_books_outlined, color: p.accent, value: '$saved', label: 'Words saved', onTap: () => context.go('/words')),
      ],
    );
  }
}
