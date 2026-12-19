import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/config.dart';
import '../../core/entitlements.dart';
import '../../core/providers.dart';
import '../../core/site_links.dart';
import '../../theme/colors.dart';
import '../../widgets/common.dart';
import '../../widgets/logo.dart';
import '../../widgets/sheets.dart';
import '../auth/guest_prompt.dart' show showSignInSheet;
import 'billing.dart';
import 'premium_format.dart';
import 'purchase_controller.dart';
import '../../widgets/nav.dart';
import '../../core/platform/app_platform.dart';

/// The Premium benefits, in the design's order.
const premiumBenefits = [
  'Unlimited word and sentence translations',
  'AI explain: grammar and meaning in your language',
  'Unlimited saved words, clip flashcards, PDF export',
  'Unlimited dictation and detailed progress stats',
  'Use on up to 3 devices: phone, tablet or web',
];

/// Which benefit a paywall entry point ([feature] of showPremium) is about, or null.
int? benefitFor(String feature) {
  final f = feature.toLowerCase();
  if (f.contains('translat')) return 0;
  if (f.contains('explain')) return 1;
  if (f.contains('word') || f.contains('pdf') || f.contains('flashcard') || f.contains('moment in the video') || f.contains('clip')) return 2;
  if (f.contains('dictation') || f.contains('stats') || f.contains('progress')) return 3;
  if (f.contains('device')) return 4;
  return null;
}

/// Route /premium?feature=... (designs Premium / PremiumLight): benefits, the two
/// plans, the 7-day free trial and the store purchase. On the web and in the static
/// preview there is no store: the plans are shown and buying is explained to happen
/// in the iOS / Android app.
class PremiumScreen extends ConsumerStatefulWidget {
  const PremiumScreen({super.key, this.feature = '', this.resumeBuy});

  /// What the learner tried to use when this opened (highlighted in the list).
  final String feature;

  /// A plan (product id) the learner chose before signing in with email: once the
  /// store is ready and they are signed in, its purchase starts (review #30).
  final String? resumeBuy;

  @override
  ConsumerState<PremiumScreen> createState() => _PremiumScreenState();
}

class _PremiumScreenState extends ConsumerState<PremiumScreen> {
  late String _selected = PremiumProducts.all.contains(widget.resumeBuy) ? widget.resumeBuy! : PremiumProducts.twelveMonths;
  late bool _resumePending = PremiumProducts.all.contains(widget.resumeBuy);

  /// Starts the purchase the learner chose before signing in, once.
  void _maybeResume(PurchaseState st) {
    if (!_resumePending || !st.storeReady || st.busy) return;
    _resumePending = false;
    if (!ref.read(authServiceProvider).current.signedIn || ref.read(entitlementProvider).isPremium) return;
    final plan = st.plans.where((p) => p.productId == _selected).firstOrNull;
    if (plan != null) ref.read(purchaseControllerProvider.notifier).buy(plan);
  }

  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (!mounted) return;
      ref.read(purchaseControllerProvider.notifier).loadPlans();
      ref.read(entitlementProvider.notifier).refresh(minInterval: const Duration(seconds: 20));
    });
  }

  void _close() => popOrGo(context, '/profile');

  @override
  Widget build(BuildContext context) {
    final ent = ref.watch(entitlementProvider);
    final purchase = ref.watch(purchaseControllerProvider);
    ref.listen(purchaseControllerProvider.select((s) => s.message), (_, m) {
      if (m != null && m.isNotEmpty) HapticFeedback.mediumImpact();
    });
    if (_resumePending) {
      ref.listen(purchaseControllerProvider, (_, st) => _maybeResume(st));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _maybeResume(ref.read(purchaseControllerProvider));
      });
    }
    final Widget body;
    if (ent.isPremium) {
      body = _PremiumActive(ent: ent, justBought: purchase.phase == PurchasePhase.success);
    } else {
      body = _Paywall(feature: widget.feature, selected: _selected, onSelect: (id) => setState(() => _selected = id), ent: ent);
    }
    return Scaffold(
      // The close button has its own bar: the page scrolls below it, never under it
      // (review #27).
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 52,
              child: Align(
                alignment: Alignment.topRight,
                child: Padding(
                  padding: const EdgeInsets.only(right: 8, top: 4),
                  child: IconButton(
                    key: const ValueKey('premium-close'),
                    onPressed: _close,
                    icon: Icon(Icons.close_rounded, size: 24, color: context.pal.muted),
                    tooltip: 'Close',
                  ),
                ),
              ),
            ),
            Expanded(child: body),
          ],
        ),
      ),
    );
  }
}

/// Logo + PREMIUM pill.
class PremiumBadgeRow extends StatelessWidget {
  const PremiumBadgeRow({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Row(
      children: [
        const AppLogo(size: 44),
        const SizedBox(width: 10),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(color: p.primaryFill, borderRadius: BorderRadius.circular(999)),
          child: Text(
            'PREMIUM',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, letterSpacing: 0.5, color: p.primaryInk),
          ),
        ),
      ],
    );
  }
}

class _Benefit extends StatelessWidget {
  const _Benefit(this.text, {this.highlight = false});
  final String text;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final row = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 22,
          height: 22,
          decoration: BoxDecoration(color: p.accentSoft, shape: BoxShape.circle),
          child: Icon(Icons.check_rounded, size: 14, color: p.isDark ? StColors.green : p.accent),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            text,
            style: TextStyle(fontSize: 15, height: 1.4, color: p.text, fontWeight: highlight ? FontWeight.w700 : FontWeight.w400),
          ),
        ),
      ],
    );
    // Every row is inset like the highlighted one so the checks line up.
    if (!highlight) return Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: row);
    // The benefit the learner just tried to use.
    return Container(
      key: const ValueKey('premium-highlight'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: p.accentSoft.withValues(alpha: p.isDark ? 0.55 : 0.8),
        borderRadius: BorderRadius.circular(12),
      ),
      child: row,
    );
  }
}

class _Paywall extends ConsumerWidget {
  const _Paywall({required this.feature, required this.selected, required this.onSelect, required this.ent});
  final String feature;
  final String selected;
  final ValueChanged<String> onSelect;
  final Entitlement ent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final st = ref.watch(purchaseControllerProvider);
    final billing = ref.watch(billingProvider);
    final plans = st.plans;
    final plan = plans.firstWhere((x) => x.productId == selected, orElse: () => plans.first);
    final save = savePercent(plans);
    final highlight = benefitFor(feature);
    final trial = plan.freeTrial;
    final ctrl = ref.read(purchaseControllerProvider.notifier);

    // The account has Premium, but not on this device (device limit).
    final elsewhere = ent.hasAccountPremium && !ent.isPremium;

    final String cta;
    VoidCallback? onCta;
    if (elsewhere) {
      cta = 'Use Premium on this device';
      onCta = () => context.push('/devices/limit');
    } else if (!billing.supported) {
      // No store here (web, static preview): say so up front, not only after a tap.
      cta = 'Get Premium in the app';
      onCta = () => showGetInAppSheet(context);
    } else if (!st.storeReady && !st.loading) {
      cta = 'Try again';
      onCta = ctrl.loadPlans;
    } else {
      cta = trial ? 'Start 7-day free trial' : 'Continue';
      onCta = st.storeReady ? () => startPremiumPurchase(context, ref, plan, feature: feature) : null;
    }
    final busy = st.loading || st.busy;

    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: box.maxHeight - 16),
          child: IntrinsicHeight(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const PremiumBadgeRow(),
                const SizedBox(height: 16),
                Semantics(
                  header: true,
                  child: Text(
                    'Understand every word you hear',
                    style: TextStyle(fontSize: 28, height: 1.2, fontWeight: FontWeight.w800, letterSpacing: -0.6, color: p.text),
                  ),
                ),
                const SizedBox(height: 18),
                for (var i = 0; i < premiumBenefits.length; i++) ...[
                  if (i > 0) const SizedBox(height: 12),
                  _Benefit(premiumBenefits[i], highlight: i == highlight),
                ],
                const SizedBox(height: 26),
                for (var i = 0; i < plans.length; i++) ...[
                  if (i > 0) const SizedBox(height: 14),
                  _PlanCard(
                    plan: plans[i],
                    selected: plans[i].productId == plan.productId,
                    badge: plans[i].months == 12 && save != null ? 'SAVE $save%' : null,
                    onTap: busy ? null : () => onSelect(plans[i].productId),
                  ),
                ],
                const Expanded(child: SizedBox(height: 16)),
                if (!billing.supported && !elsewhere) ...[
                  const _Note(webBuyNote, icon: Icons.phone_iphone_rounded, noteKey: ValueKey('premium-web-note')),
                  const SizedBox(height: 12),
                ],
                if (st.message != null) ...[_Note(st.message!), const SizedBox(height: 12)],
                if (st.phase == PurchasePhase.pending && st.message == null) ...[
                  const _Note('Payment is pending. Premium turns on as soon as the store confirms it.'),
                  const SizedBox(height: 12),
                ],
                PrimaryButton(key: const ValueKey('premium-cta'), label: cta, height: 54, loading: busy, onPressed: onCta),
                const SizedBox(height: 8),
                Text(
                  trial ? '7 days free, then ${plan.price} for ${plan.months} months' : '${plan.price} for ${plan.months} months, renews automatically',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: p.text),
                ),
                const SizedBox(height: 4),
                Text(
                  'Both plans start with 7 days free. Cancel anytime in your store settings. Videos are always free, no ads.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, height: 1.5, color: p.muted),
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    _Link(
                      billing.supported ? 'Restore purchase' : 'Restore in the app',
                      onTap: busy ? null : () => billing.supported ? ctrl.restore() : showGetInAppSheet(context, restore: true),
                    ),
                    _Link('Terms', onTap: () => openSite(SitePages.terms)),
                    _Link('Privacy', onTap: () => openSite(SitePages.privacy)),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PlanCard extends StatelessWidget {
  const _PlanCard({required this.plan, required this.selected, required this.onTap, this.badge});
  final StorePlan plan;
  final bool selected;
  final String? badge;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final borderColor = selected ? p.text : (p.isDark ? p.border : const Color(0xFFD6D6D6));
    return Semantics(
      selected: selected,
      button: true,
      inMutuallyExclusiveGroup: true,
      label: '${plan.months} months, ${plan.price}',
      excludeSemantics: true,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Material(
            color: p.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: borderColor, width: 1.5),
            ),
            child: InkWell(
              key: ValueKey('plan-${plan.productId}'),
              borderRadius: BorderRadius.circular(16),
              onTap: onTap == null
                  ? null
                  : () {
                      HapticFeedback.selectionClick();
                      onTap!();
                    },
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    Container(
                      width: 22,
                      height: 22,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: selected ? p.text : p.faint, width: 2),
                      ),
                      child: selected
                          ? Container(
                              width: 12,
                              height: 12,
                              decoration: BoxDecoration(color: p.text, shape: BoxShape.circle),
                            )
                          : null,
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${plan.months} months',
                            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: p.text),
                          ),
                          const SizedBox(height: 2),
                          Text('${monthlyPrice(plan)} a month', style: TextStyle(fontSize: 13, color: p.muted)),
                        ],
                      ),
                    ),
                    Text(
                      plan.price,
                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: p.text),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (badge != null)
            Positioned(
              top: -11,
              right: 14,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(color: p.isDark ? StColors.green : StColors.lGreen, borderRadius: BorderRadius.circular(999)),
                child: Text(
                  badge!,
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: p.isDark ? StColors.greenInk : Colors.white),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The web paywall's up-front line: there is no store here.
const webBuyNote =
    'On the web, Premium is bought in the Solo Tube app for iPhone, iPad or Android (App Store or Google Play), with the same 7-day free trial. '
    'Sign in there with the same account and Premium works here too.';

class _Note extends StatelessWidget {
  const _Note(this.text, {this.icon = Icons.info_outline_rounded, this.noteKey = const ValueKey('premium-note')});
  final String text;
  final IconData icon;
  final Key noteKey;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Semantics(
      liveRegion: true,
      child: Container(
        key: noteKey,
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(12)),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 18, color: p.muted),
            const SizedBox(width: 10),
            Expanded(
              child: Text(text, style: TextStyle(fontSize: 13, height: 1.45, color: p.text2)),
            ),
          ],
        ),
      ),
    );
  }
}

class _Link extends StatelessWidget {
  const _Link(this.label, {required this.onTap});
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: onTap,
    style: TextButton.styleFrom(
      foregroundColor: context.pal.text2,
      minimumSize: const Size(44, 40),
      padding: const EdgeInsets.symmetric(horizontal: 9),
      textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500, fontFamily: 'Inter'),
    ),
    child: Text(label),
  );
}

/// Buys [plan]. A guest signs in first (review #30): a subscription bought on an
/// anonymous account would only come back through Restore after a reinstall. Apple
/// and Google sign in inside the sheet and the purchase goes on at once; the email
/// flow leaves for the sign-in screen and comes back here with the plan, which then
/// starts ([PremiumScreen.resumeBuy]). Without any sign-in method (a development
/// build) the guest buys as before.
Future<void> startPremiumPurchase(BuildContext context, WidgetRef ref, StorePlan plan, {String feature = ''}) async {
  final auth = ref.read(authServiceProvider);
  final ctrl = ref.read(purchaseControllerProvider.notifier);
  if (!auth.current.signedIn && (auth.supportsApple || auth.supportsGoogle || auth.supportsEmail)) {
    final back = Uri(path: '/premium', queryParameters: {if (feature.isNotEmpty) 'feature': feature, 'buy': plan.productId}).toString();
    final signedIn = await showSignInSheet(
      context,
      ref,
      icon: Icons.workspace_premium_outlined,
      title: 'Sign in to start Premium',
      body: 'Premium belongs to your account: it works on your other devices and comes back if you reinstall. Sign in and your purchase continues right away.',
      emailReturnTo: back,
    );
    if (!signedIn || !context.mounted) return;
    ctrl.accountChanged(); // the purchase goes to the account just signed in to
  }
  await ctrl.buy(plan);
}

/// Where the learner manages (cancels, changes) their store subscription.
Uri manageSubscriptionUrl(SubscriptionInfo? s) {
  if (s?.platform == 'google' || (s == null && !AppPlatform.isWeb && defaultTargetPlatform == TargetPlatform.android)) {
    return Uri.https('play.google.com', '/store/account/subscriptions', {if (s != null) 'sku': s.productId, 'package': AppConfig.androidPackage});
  }
  return Uri.https('apps.apple.com', '/account/subscriptions');
}

/// Web and static preview: Premium is bought in the iOS / Android app.
Future<void> showGetInAppSheet(BuildContext context, {bool restore = false}) => showAppSheet<void>(
  context: context,
  builder: (context) {
    final p = context.pal;
    return SheetSurface(
      key: const ValueKey('premium-in-app-sheet'),
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: Container(
              width: 56,
              height: 56,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(16)),
              child: Icon(Icons.phone_iphone_rounded, color: p.text, size: 28),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            restore ? 'Restore in the app' : 'Get Premium in the app',
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: p.text),
          ),
          const SizedBox(height: 8),
          Text(
            restore
                ? 'Purchases are restored in the Solo Tube app for iPhone, iPad or Android: open Premium there and tap Restore purchase. Signed in with the same account, Premium then works here too.'
                : 'Premium is bought in the Solo Tube app for iPhone, iPad or Android, through the App Store or Google Play, with the 7-day free trial. Sign in there with the same account and Premium works here too, on up to 3 devices.',
            style: TextStyle(fontSize: 15, height: 1.45, color: p.muted),
          ),
          const SizedBox(height: 18),
          StoreButtons(appStore: AppConfig.appStoreUrl, playStore: AppConfig.playStoreUrl),
          const SizedBox(height: 12),
          PrimaryButton(label: 'OK', height: 52, onPressed: () => Navigator.of(context).pop()),
        ],
      ),
    );
  },
);

/// App Store and Google Play buttons of the "Get Premium in the app" sheet (QA round
/// 6 iPad L2: OK was its only action). A store without a URL yet (the app isn't
/// published) shows a disabled "Coming soon" button. The store of the learner's
/// device comes first: Apple's on an iPhone, an iPad (which may report itself as a
/// Mac) or a Mac, Google's otherwise.
class StoreButtons extends StatelessWidget {
  const StoreButtons({super.key, required this.appStore, required this.playStore, this.platform});
  final String appStore;
  final String playStore;

  /// Overrides [defaultTargetPlatform] (tests).
  final TargetPlatform? platform;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final apple = switch (platform ?? defaultTargetPlatform) {
      TargetPlatform.iOS || TargetPlatform.macOS => true,
      _ => false,
    };
    Widget store(String name, IconData icon, String url) {
      final uri = url.isEmpty ? null : Uri.tryParse(url);
      return Expanded(
        child: Semantics(
          label: uri == null ? '$name, coming soon' : 'Open $name',
          excludeSemantics: true,
          button: true,
          enabled: uri != null,
          child: OutlinedButton(
            key: ValueKey('store-$name'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 52),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              foregroundColor: p.text,
              side: BorderSide(color: p.border),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            onPressed: uri == null ? null : () => openExternal(uri),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 20),
                const SizedBox(width: 6),
                Flexible(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(name, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                      if (uri == null) Text('Coming soon', style: TextStyle(fontSize: 11, color: p.muted)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final stores = [
      store('App Store', Icons.apple, appStore),
      store('Google Play', Icons.shop_rounded, playStore),
    ];
    return Row(children: [stores[apple ? 0 : 1], const SizedBox(width: 10), stores[apple ? 1 : 0]]);
  }
}

/// Premium is on for this device: plan, renewal, manage, devices.
class _PremiumActive extends ConsumerWidget {
  const _PremiumActive({required this.ent, required this.justBought});
  final Entitlement ent;
  final bool justBought;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.pal;
    final sub = ent.subscription;
    final until = ent.premiumUntil;
    final signedIn = (ref.watch(authStateProvider).value ?? ref.read(authServiceProvider).current).signedIn;
    String line;
    if (sub == null) {
      line = until == null ? 'Premium is on for this account.' : 'Premium until ${formatDate(until)}.';
    } else if (sub.isTrial) {
      line = 'Free trial until ${until == null ? '' : formatDate(until)}. Then your ${sub.planName} starts${sub.autoRenew ? '' : ' unless you cancelled it'}.';
    } else if (sub.autoRenew) {
      line = 'Your ${sub.planName} renews on ${until == null ? '' : formatDate(until)} in ${sub.storeName}.';
    } else {
      line = 'Your ${sub.planName} ends on ${until == null ? '' : formatDate(until)}. It won’t renew.';
    }
    if (sub?.sandbox ?? false) line += ' This is a store test purchase.';
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
      children: [
        const PremiumBadgeRow(),
        const SizedBox(height: 16),
        Semantics(
          header: true,
          child: Text(
            justBought ? 'Welcome to Premium' : 'You’re Premium',
            key: const ValueKey('premium-active-title'),
            style: TextStyle(fontSize: 28, height: 1.2, fontWeight: FontWeight.w800, letterSpacing: -0.6, color: p.text),
          ),
        ),
        const SizedBox(height: 8),
        Text(line, style: TextStyle(fontSize: 15, height: 1.45, color: p.muted)),
        const SizedBox(height: 20),
        for (var i = 0; i < premiumBenefits.length; i++) ...[if (i > 0) const SizedBox(height: 12), _Benefit(premiumBenefits[i])],
        const SizedBox(height: 28),
        if (justBought && !signedIn) ...[
          PrimaryButton(label: 'Sign in to use it on all devices', height: 54, onPressed: () => context.push('/signin')),
          const SizedBox(height: 10),
        ] else ...[
          PrimaryButton(label: 'Start learning', height: 54, onPressed: () => popOrGo(context, '/home')),
          const SizedBox(height: 10),
        ],
        SecondaryButton(label: 'Devices', icon: const Icon(Icons.devices_rounded, size: 20), onPressed: () => context.push('/settings/devices')),
        if (sub != null) ...[
          const SizedBox(height: 10),
          SecondaryButton(
            label: 'Manage subscription',
            onPressed: () async {
              try {
                await launchUrl(manageSubscriptionUrl(sub), mode: LaunchMode.externalApplication);
              } catch (_) {}
            },
          ),
        ],
      ],
    );
  }
}
