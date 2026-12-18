import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/share_link.dart';
import '../../core/streak.dart';
import '../../core/words.dart';
import '../../theme/colors.dart';

const _shareUrl = String.fromEnvironment('SHARE_URL', defaultValue: 'https://watchsolotube.com');

const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

/// Text shared from "Share my streak" (wave 3 adds a share image).
String streakShareText(int days) => days > 0
    ? 'I’m on a $days-day streak learning English with real YouTube videos on Solo Tube! $_shareUrl'
    : 'I’m learning English with real YouTube videos on Solo Tube. $_shareUrl';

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
              padding: const EdgeInsets.fromLTRB(6, 0, 8, 0),
              child: Row(
                children: [
                  IconButton(
                    onPressed: () => context.canPop() ? context.pop() : context.go('/profile'),
                    icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
                    tooltip: 'Back',
                  ),
                  const SizedBox(width: 4),
                  const Text('Your streak', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                ],
              ),
            ),
            Expanded(
              // The action sits at the bottom when everything fits, and after the
              // calendar (never over it) on a short screen.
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
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                        child: Builder(
                          // Nothing to brag about at 0 days: the action starts a streak instead.
                          builder: (context) => s.current > 0
                              ? _BottomAction(icon: Icons.ios_share_rounded, label: 'Share my streak', onPressed: () => _share(context, s.current))
                              : _BottomAction(icon: Icons.play_arrow_rounded, label: 'Watch a video', onPressed: () => context.go('/home')),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _share(BuildContext context, int days) async {
    HapticFeedback.lightImpact();
    final box = context.findRenderObject() as RenderBox?;
    final outcome = await shareLink(
      title: 'My Solo Tube streak',
      text: streakShareText(days),
      origin: box == null ? null : box.localToGlobal(Offset.zero) & box.size,
    );
    if (context.mounted) showShareOutcome(context, outcome);
  }
}

class _BottomAction extends StatelessWidget {
  const _BottomAction({required this.icon, required this.label, required this.onPressed});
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

/// This month's days in rows of seven, up to the row with today; active days in
/// gold, today outlined.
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
          // Rows of seven up to the one with today (later rows are all future days).
          for (var row = 0; row * 7 < daysInMonth && row * 7 < now.day; row++)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  for (var i = 0; i < 7; i++)
                    if (row * 7 + i + 1 <= daysInMonth) cell(row * 7 + i + 1) else const Expanded(child: SizedBox(height: 38)),
                ],
              ),
            ),
        ],
      ),
    );
  }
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
