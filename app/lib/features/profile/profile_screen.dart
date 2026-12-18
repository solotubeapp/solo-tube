import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/entitlements.dart';
import '../../core/providers.dart';
import '../../core/streak.dart';
import '../../core/words.dart';
import '../../models/level.dart';
import '../../theme/colors.dart';
import '../channels/follow_controller.dart';
import 'profile_providers.dart';
import 'saved_videos.dart';

/// Profile (design: Profile): who you are, the Premium entry, streak / time / words,
/// minutes watched this week, and your lists. Settings live behind the gear.
class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final profile = ref.watch(profileProvider);
    final authState = ref.watch(authStateProvider).value ?? ref.read(authServiceProvider).current;
    final premium = ref.watch(entitlementProvider).isPremium;
    final info = LevelInfo.of(profile.level);
    final name = authState.signedIn ? (authState.displayName?.isNotEmpty == true ? authState.displayName! : (authState.email ?? 'Signed in')) : 'Guest';
    final initial = authState.signedIn && name.isNotEmpty ? name.characters.first.toUpperCase() : null;

    return Scaffold(
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(serverWatchTimeProvider);
            ref.invalidate(followedChannelsProvider);
            await Future.wait([ref.read(savedVideosProvider.notifier).sync(), ref.read(serverWatchTimeProvider.future)]);
          },
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: const Text('Profile', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, letterSpacing: -0.5)),
                    ),
                  ),
                  IconButton(onPressed: () => context.push('/settings'), icon: const Icon(Icons.settings_outlined, size: 26), tooltip: 'Settings'),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  CircleAvatar(
                    radius: 30,
                    backgroundColor: p.raised,
                    child: initial != null
                        ? Text(
                            initial,
                            style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: p.text),
                          )
                        : Icon(Icons.person_rounded, size: 30, color: p.muted),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${info.cefr} ${info.title} · ${premium ? 'Premium' : 'Free plan'}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 14, color: p.muted),
                        ),
                      ],
                    ),
                  ),
                  if (!authState.signedIn)
                    SizedBox(
                      height: 36,
                      child: FilledButton(
                        onPressed: () => context.push('/signin'),
                        style: FilledButton.styleFrom(backgroundColor: p.primaryFill, foregroundColor: p.primaryInk, shape: const StadiumBorder()),
                        child: const Text('Sign in', style: TextStyle(fontWeight: FontWeight.w700)),
                      ),
                    ),
                ],
              ),
              if (!premium) ...[const SizedBox(height: 16), const PremiumBanner()],
              const SizedBox(height: 12),
              const ProfileStats(),
              const SizedBox(height: 12),
              const MinutesWatchedCard(),
              const SizedBox(height: 12),
              const ProfileLists(),
            ],
          ),
        ),
      ),
    );
  }
}

/// "Try Premium free for 7 days": the entry to the Premium screen (wave 3 builds it).
class PremiumBanner extends StatelessWidget {
  const PremiumBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final tint = StColors.green.withValues(alpha: 0.10);
    return Semantics(
      button: true,
      child: Material(
        color: Color.alphaBlend(tint, p.surface),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: StColors.green.withValues(alpha: 0.35)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => showPremium(context, feature: 'The 7-day free trial'),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
            child: Row(
              children: [
                Icon(Icons.workspace_premium_outlined, color: p.accent, size: 26),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Try Premium free for 7 days', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 2),
                      Text('Unlimited translations, AI explain, clip flashcards', style: TextStyle(fontSize: 13, height: 1.3, color: p.text2)),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right_rounded, color: p.muted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Streak, time watched this week and words saved.
class ProfileStats extends ConsumerWidget {
  const ProfileStats({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final now = ref.watch(minuteClockProvider);
    final streak = ref.watch(streakProvider).at(now).current;
    final week = ref.watch(weekWatchProvider).fold<int>(0, (a, d) => a + d.seconds);
    final saved = ref.watch(savedWordsProvider).length;
    final dark = p.isDark;
    Widget tile({required IconData icon, required Color color, required String value, required String label, VoidCallback? onTap}) => Expanded(
      child: Semantics(
        button: onTap != null,
        label: '$label: $value',
        excludeSemantics: true,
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
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(value, maxLines: 1, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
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
        ),
      ),
    );
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          tile(
            icon: Icons.local_fire_department_outlined,
            color: dark ? StColors.gold : p.text2,
            value: '$streak ${streak == 1 ? 'day' : 'days'}',
            label: 'Streak',
            onTap: () => context.push('/streak'),
          ),
          const SizedBox(width: 8),
          tile(icon: Icons.schedule_rounded, color: p.muted, value: formatWatchTime(week), label: 'This week'),
          const SizedBox(width: 8),
          tile(icon: Icons.library_books_outlined, color: p.accent, value: '$saved', label: 'Words saved', onTap: () => context.go('/words')),
        ],
      ),
    );
  }
}

/// Minutes watched on each of the last 7 days (today highlighted).
class MinutesWatchedCard extends ConsumerWidget {
  const MinutesWatchedCard({super.key});

  static const _letters = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];
  static const _names = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final days = ref.watch(weekWatchProvider);
    final maxSec = days.fold<int>(0, (a, d) => d.seconds > a ? d.seconds : a);
    const barMax = 64.0, barMin = 6.0;
    final summary = [for (final d in days) '${_names[d.date.weekday - 1]} ${formatWatchTime(d.seconds)}'].join(', ');
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(16)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text('Minutes watched', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
              ),
              Text('Last 7 days', style: TextStyle(fontSize: 12, color: p.muted)),
            ],
          ),
          const SizedBox(height: 14),
          Semantics(
            label: 'Minutes watched, last 7 days: $summary',
            excludeSemantics: true,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final d in days)
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          height: barMax,
                          child: Align(
                            alignment: Alignment.bottomCenter,
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 300),
                              curve: Curves.easeOut,
                              width: 18,
                              height: maxSec == 0 ? barMin : (barMin + (barMax - barMin) * d.seconds / maxSec),
                              decoration: BoxDecoration(
                                color: d.isToday
                                    ? StColors.green
                                    : (p.isDark ? (d.seconds > 0 ? p.raised : p.raised.withValues(alpha: 0.5)) : (d.seconds > 0 ? p.faint : p.track)),
                                borderRadius: BorderRadius.circular(5),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          _letters[d.date.weekday - 1],
                          style: TextStyle(fontSize: 11, fontWeight: d.isToday ? FontWeight.w700 : FontWeight.w500, color: d.isToday ? p.text : p.muted),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Saved videos, Channels you follow, Watch history.
class ProfileLists extends ConsumerWidget {
  const ProfileLists({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final saved = ref.watch(savedVideosProvider).length;
    final following = ref.watch(followedChannelsProvider).value?.length;
    Widget row(IconData icon, String title, String route, {String? value}) => ListTile(
      minTileHeight: 52,
      leading: Icon(icon, size: 22, color: p.muted),
      title: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (value != null) Text(value, style: TextStyle(fontSize: 14, color: p.muted)),
          const SizedBox(width: 4),
          Icon(Icons.chevron_right_rounded, color: p.muted),
        ],
      ),
      onTap: () => context.push(route),
    );
    return Container(
      decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(16)),
      clipBehavior: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          children: [
            row(Icons.bookmark_border_rounded, 'Saved videos', '/saved', value: saved > 0 ? '$saved' : null),
            row(Icons.people_outline_rounded, 'Channels you follow', '/following', value: following != null && following > 0 ? '$following' : null),
            row(Icons.history_rounded, 'Watch history', '/history'),
            row(Icons.card_giftcard_rounded, 'Invite friends', '/invite', value: 'Get +100'), // wave 3
          ],
        ),
      ),
    );
  }
}
