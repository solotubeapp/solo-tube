import 'dart:ui' show ImageFilter;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/entitlements.dart';
import '../../core/providers.dart';
import '../../core/streak.dart';
import '../../models/premium.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../profile/video_list_screens.dart' show ProfilePageHeader;

/// Days shown on the detailed stats screen.
const statsDays = 30;

/// The last 30 days of learning (GET /v1/me/stats, Premium only). Reloaded when the
/// learner's plan changes.
final learningStatsProvider = FutureProvider.autoDispose<LearningStats>((ref) {
  ref.watch(entitlementProvider.select((e) => e.isPremium));
  final now = ref.read(clockProvider)();
  return ref.read(repositoryProvider).stats(statsDays, now.timeZoneOffset.inMinutes);
});

String _minutes(int sec) {
  final m = (sec / 60).round();
  if (m < 60) return '${m}m';
  return '${m ~/ 60}h ${(m % 60).toString().padLeft(2, '0')}m';
}

const _monthShort = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
String _dayLabel(DateTime d) => '${d.day} ${_monthShort[d.month - 1]}';

/// Route /stats: detailed progress stats (Premium). Free learners see what it looks
/// like, blurred, with the way to Premium.
class StatsScreen extends ConsumerWidget {
  const StatsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final premium = ref.watch(entitlementProvider).isPremium;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const ProfilePageHeader('Detailed stats'),
            Expanded(child: premium ? const _PremiumStats() : const StatsTeaser()),
          ],
        ),
      ),
    );
  }
}

class _PremiumStats extends ConsumerWidget {
  const _PremiumStats();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final async = ref.watch(learningStatsProvider);
    final pad = EdgeInsets.fromLTRB(16, 4, 16, 32 + MediaQuery.paddingOf(context).bottom);
    return async.when(
      skipLoadingOnRefresh: true,
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => ListView(
        padding: pad,
        children: [
          const SizedBox(height: 40),
          Text(
            e is PremiumRequiredException ? 'Detailed stats need Premium on this device.' : 'Couldn’t load your stats. Check your connection.',
            textAlign: TextAlign.center,
            style: TextStyle(color: p.muted),
          ),
          const SizedBox(height: 12),
          Center(
            child: e is PremiumRequiredException
                ? TextButton(
                    onPressed: () => showPremium(context, feature: 'Detailed stats'),
                    child: const Text('See Premium'),
                  )
                : TextButton(onPressed: () => ref.invalidate(learningStatsProvider), child: const Text('Try again')),
          ),
        ],
      ),
      data: (s) => RefreshIndicator(
        onRefresh: () => ref.refresh(learningStatsProvider.future),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: pad,
          children: [StatsBody(stats: s)],
        ),
      ),
    );
  }
}

/// Tiles and charts of [stats] (also drawn, with sample data, behind the Free teaser).
class StatsBody extends StatelessWidget {
  const StatsBody({super.key, required this.stats});
  final LearningStats stats;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final acc = stats.accuracy;
    final activeDays = stats.days.where((d) => d.watchSec > 0 || d.reviews > 0).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Last $statsDays days', style: TextStyle(fontSize: 13, color: p.muted)),
        const SizedBox(height: 10),
        Row(
          children: [
            _StatTile(label: 'Time watched', value: _minutes(stats.watchSec), keyName: 'watch'),
            const SizedBox(width: 8),
            _StatTile(label: 'Active days', value: '$activeDays of ${stats.days.length}', keyName: 'active'),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            _StatTile(label: 'Words learned', value: '${stats.wordsLearned} of ${stats.wordsSaved}', keyName: 'learned'),
            const SizedBox(width: 8),
            _StatTile(label: 'Review accuracy', value: acc == null ? '–' : '${(acc * 100).round()}%', keyName: 'accuracy'),
          ],
        ),
        const SizedBox(height: 12),
        DailyBars(title: 'Minutes watched', days: stats.days, valueOf: (d) => d.watchSec / 60, labelOf: (d) => _minutes(d.watchSec)),
        const SizedBox(height: 12),
        DailyBars(
          title: 'Flashcard reviews',
          days: stats.days,
          valueOf: (d) => d.reviews.toDouble(),
          labelOf: (d) => stats.accuracyKnown && d.reviews > 0 ? '${d.reviews} reviews, ${d.correct} remembered' : '${d.reviews} reviews',
        ),
        const SizedBox(height: 12),
        DailyBars(title: 'Words saved', days: stats.days, valueOf: (d) => d.saved.toDouble(), labelOf: (d) => '${d.saved} words'),
        const SizedBox(height: 12),
        Text('A word counts as learned when you remember it for 3 weeks or more between reviews.', style: TextStyle(fontSize: 12, height: 1.5, color: p.muted)),
      ],
    );
  }
}

class _StatTile extends StatelessWidget {
  const _StatTile({required this.label, required this.value, required this.keyName});
  final String label, value, keyName;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Expanded(
      child: Semantics(
        label: '$label: $value',
        excludeSemantics: true,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(16)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  value,
                  key: ValueKey('stat-$keyName'),
                  maxLines: 1,
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: p.text),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: p.muted),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One bar per day (oldest left, today right, highlighted). Tapping or hovering a bar
/// shows its day and value.
class DailyBars extends StatelessWidget {
  const DailyBars({super.key, required this.title, required this.days, required this.valueOf, required this.labelOf});
  final String title;
  final List<StatsDay> days;
  final double Function(StatsDay) valueOf;
  final String Function(StatsDay) labelOf;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final maxV = days.fold<double>(0, (a, d) => valueOf(d) > a ? valueOf(d) : a);
    const barMax = 72.0, barMin = 3.0;
    final total = days.fold<double>(0, (a, d) => a + valueOf(d));
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(16)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: p.text),
          ),
          const SizedBox(height: 14),
          Semantics(
            label:
                '$title, last ${days.length} days: ${total == 0 ? 'none yet' : [for (final d in days)
                        if (valueOf(d) > 0) '${_dayLabel(d.day)} ${labelOf(d)}'].join(', ')}',
            excludeSemantics: true,
            child: SizedBox(
              height: barMax,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  for (var i = 0; i < days.length; i++)
                    Expanded(
                      child: Tooltip(
                        message: '${_dayLabel(days[i].day)}: ${labelOf(days[i])}',
                        triggerMode: TooltipTriggerMode.tap,
                        child: Container(
                          color: Colors.transparent,
                          height: barMax,
                          alignment: Alignment.bottomCenter,
                          padding: const EdgeInsets.symmetric(horizontal: 1),
                          child: Container(
                            height: maxV == 0 || valueOf(days[i]) == 0 ? barMin : barMin + (barMax - barMin) * valueOf(days[i]) / maxV,
                            decoration: BoxDecoration(
                              color: valueOf(days[i]) == 0 ? p.track : (i == days.length - 1 ? StColors.green : (p.isDark ? const Color(0xFF6B6B6B) : p.faint)),
                              borderRadius: const BorderRadius.vertical(top: Radius.circular(3)),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),
          if (days.isNotEmpty)
            Row(
              children: [
                Text(_dayLabel(days.first.day), style: TextStyle(fontSize: 11, color: p.muted)),
                const Spacer(),
                Text(
                  'Today',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: p.text),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

/// Free: a blurred look at the stats and the way to Premium.
class StatsTeaser extends StatelessWidget {
  const StatsTeaser({super.key});

  static LearningStats sample(DateTime now) {
    final today = DateTime(now.year, now.month, now.day);
    const pattern = [12, 0, 25, 18, 30, 8, 0, 22, 35, 15, 0, 28, 40, 20, 10, 0, 32, 26, 14, 38, 0, 24, 30, 18, 12, 45, 20, 0, 34, 28];
    return LearningStats(
      days: [
        for (var i = 0; i < statsDays; i++)
          StatsDay(
            day: today.subtract(Duration(days: statsDays - 1 - i)),
            watchSec: pattern[i] * 60,
            reviews: pattern[i] ~/ 2,
            correct: pattern[i] ~/ 3,
            saved: pattern[i] ~/ 6,
          ),
      ],
      wordsSaved: 212,
      wordsLearned: 64,
      reviews: 300,
      correct: 246,
      watchSec: 9 * 3600,
      accuracyKnown: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        key: const ValueKey('stats-teaser'),
        padding: EdgeInsets.fromLTRB(16, 4, 16, 24 + MediaQuery.paddingOf(context).bottom),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ExcludeSemantics(
              child: SizedBox(
                height: 260,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: ImageFiltered(
                          imageFilter: ImageFilter.blur(sigmaX: 5, sigmaY: 5),
                          child: OverflowBox(
                            alignment: Alignment.topCenter,
                            maxHeight: double.infinity,
                            child: StatsBody(stats: sample(DateTime.now())),
                          ),
                        ),
                      ),
                      Positioned.fill(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [p.bg.withValues(alpha: 0), p.bg]),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Icon(Icons.insights_rounded, size: 32, color: p.accent),
            const SizedBox(height: 10),
            Text(
              'See how you’re really doing',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, height: 1.25, color: p.text),
            ),
            const SizedBox(height: 8),
            Text(
              'Premium shows your minutes for every day of the last 30, the words you’ve really learned and how often you remember them in reviews.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, height: 1.5, color: p.muted),
            ),
            const SizedBox(height: 20),
            PrimaryButton(
              key: const ValueKey('stats-premium'),
              label: 'Try Premium free for 7 days',
              height: 52,
              onPressed: () => showPremium(context, feature: 'Detailed stats'),
            ),
            const SizedBox(height: 8),
            TextButton(onPressed: () => context.canPop() ? context.pop() : context.go('/profile'), child: const Text('Not now')),
          ],
        ),
      ),
    );
  }
}
