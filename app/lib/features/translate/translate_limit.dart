import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/entitlements.dart';
import '../../core/events.dart';
import '../../core/growth.dart';
import '../../core/providers.dart';
import '../../models/models.dart';
import '../../models/premium.dart';
import '../../theme/colors.dart';
import '../dictation/limit_sheet.dart';

/// Where "Invite a friend, get +100" leads (the Invite friends screen). Null hides
/// the option: the web preview can't give or claim invites, so offering one there
/// only led to "Invites work in the Solo Tube app" (QA round 5 Android L4).
final referralRouteProvider = Provider<String?>((ref) => ref.watch(growthRepositoryProvider).online ? '/invite' : null);

/// Today's Free tap-translations as the server last reported them (null: not known
/// yet, or unlimited).
class TranslationQuotaNotifier extends Notifier<TranslationQuota?> {
  @override
  TranslationQuota? build() => null;

  void set(TranslationQuota? q) => state = q;

  Future<void> refresh() async {
    try {
      state = await ref.read(repositoryProvider).translationQuota();
    } catch (_) {}
  }
}

final translationQuotaProvider = NotifierProvider<TranslationQuotaNotifier, TranslationQuota?>(TranslationQuotaNotifier.new);

/// How many Free translations are left today, counting the referral bonus (null:
/// unknown or unlimited).
int? translationsLeft(TranslationQuota? q) {
  if (q == null || q.premium || q.limit <= 0) return null;
  return (q.limit - q.used).clamp(0, q.limit) + (q.bonus > 0 ? q.bonus : 0);
}

/// From the 17th translation of the day on, the word sheet says how many are left
/// (review #26: the wall came without warning).
const translationsWarnBelow = 3;

/// A tapped word's translation: counts toward the Free daily translations. Throws
/// [TranslateLimitException] when they are used up.
final translateProvider = FutureProvider.autoDispose.family<DictEntry, (String, String)>((ref, key) async {
  try {
    final r = await ref.read(repositoryProvider).translate(key.$1, key.$2);
    if (r.quota != null) ref.read(translationQuotaProvider.notifier).set(r.quota);
    return r.entry;
  } on TranslateLimitException catch (e) {
    ref.read(translationQuotaProvider.notifier).set(e.quota);
    rethrow;
  }
});

/// "You've used today's 20 free translations" (design: LimitTranslate). Shown in
/// place of the word sheet; the video keeps playing with subtitles.
class TranslateLimitSheet extends ConsumerWidget {
  const TranslateLimitSheet({super.key, required this.quota});
  final TranslationQuota quota;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final invite = ref.watch(referralRouteProvider);
    final limit = quota.limit == 0 ? FreeLimits.translationsPerDay : quota.limit;
    return FreeLimitSheet(
      key: const ValueKey('translate-limit'),
      icon: Icons.translate_rounded,
      title: 'You’ve used today’s $limit free translations',
      body: 'The video keeps playing with subtitles. Translations reset at midnight.',
      used: quota.used,
      limit: limit,
      options: [
        LimitOption(
          icon: Icons.workspace_premium_outlined,
          title: 'Try Premium free for 7 days',
          subtitle: 'Unlimited translations, AI explain and more',
          primary: true,
          onTap: () {
            ref.read(eventsProvider).log('limit_premium', props: {'feature': 'translate'});
            Navigator.of(context).pop();
            showPremium(context, feature: 'Unlimited translations');
          },
        ),
        if (invite != null)
          LimitOption(
            icon: Icons.card_giftcard_rounded,
            iconColor: context.pal.accent,
            title: 'Invite a friend, get +100',
            subtitle: 'You both get 100 extra translations',
            onTap: () {
              final router = GoRouter.maybeOf(context);
              Navigator.of(context).pop();
              router?.push(invite);
            },
          ),
        LimitOption(
          icon: Icons.schedule_rounded,
          title: 'Wait until tomorrow',
          subtitle: '$limit new translations at 00:00',
          onTap: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }
}
