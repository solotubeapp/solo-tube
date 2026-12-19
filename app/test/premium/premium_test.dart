import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/core/config.dart';
import 'package:solo_tube/core/device_identity.dart';
import 'package:solo_tube/core/entitlements.dart';
import 'package:solo_tube/core/onboarding_gate.dart';
import 'package:solo_tube/core/platform/app_platform.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/features/premium/billing.dart';
import 'package:solo_tube/features/premium/devices_screen.dart';
import 'package:solo_tube/features/premium/premium_format.dart';
import 'package:solo_tube/features/premium/premium_screen.dart';
import 'package:solo_tube/features/premium/purchase_controller.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/models/premium.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import '../support/fakes.dart';
import '../support/fake_url_launcher.dart';
import '../support/harness.dart';

/// A store that the test drives.
class FakeBilling implements Billing {
  final ctrl = StreamController<List<StorePurchase>>.broadcast();
  bool storeAvailable = true;
  List<StorePlan> storePlans = const [
    StorePlan(productId: PremiumProducts.twelveMonths, months: 12, price: '599.000 ₫', rawPrice: 599000, currencyCode: 'VND'),
    StorePlan(productId: PremiumProducts.sixMonths, months: 6, price: '399.000 ₫', rawPrice: 399000, currencyCode: 'VND'),
  ];
  final bought = <(String, String?)>[];
  final finished = <StorePurchase>[];
  int restores = 0;

  /// What pendingPurchases() finds (Play: bought earlier, not acknowledged yet).
  List<StorePurchase> pending = const [];

  /// What the next buy() sends on the purchase stream (null: nothing, like a sheet
  /// left open).
  List<StorePurchase> Function(StorePlan)? onBuy;
  List<StorePurchase> Function()? onRestore;

  @override
  bool get supported => true;
  @override
  Stream<List<StorePurchase>> get updates => ctrl.stream;
  @override
  Future<bool> available() async => storeAvailable;
  /// Errors the store answers with.
  Object? plansError, buyError, restoreError;

  @override
  Future<List<StorePlan>> plans() async {
    if (plansError != null) throw plansError!;
    return storePlans;
  }

  @override
  Future<void> buy(StorePlan plan, {String? accountId}) async {
    if (buyError != null) throw buyError!;
    bought.add((plan.productId, accountId));
    final r = onBuy?.call(plan);
    if (r != null) scheduleMicrotask(() => ctrl.add(r));
  }

  @override
  Future<void> restore() async {
    restores++;
    if (restoreError != null) throw restoreError!;
    final r = onRestore?.call();
    if (r != null) scheduleMicrotask(() => ctrl.add(r));
  }

  @override
  Future<List<StorePurchase>> pendingPurchases() async => pending;

  @override
  Future<void> finish(StorePurchase purchase) async => finished.add(purchase);
}

StorePurchase applePurchased(String jws) =>
    StorePurchase(status: StoreStatus.purchased, productId: PremiumProducts.twelveMonths, proof: ApplePurchaseProof(jws), needsFinish: true);

StorePurchase purchased(String token, {StoreStatus status = StoreStatus.purchased, String product = PremiumProducts.twelveMonths}) => StorePurchase(
  status: status,
  productId: product,
  proof: GooglePurchaseProof(productId: product, purchaseToken: token),
  needsFinish: true,
);

final premiumUntil = DateTime.utc(2027, 12, 18);

Entitlement premiumEnt({bool autoRenew = true, DateTime? until, bool trial = false}) => Entitlement(
  isPremium: true,
  accountPremium: true,
  premiumUntil: until ?? premiumUntil,
  device: DeviceAccess.ok,
  subscription: SubscriptionInfo(
    platform: 'google',
    productId: PremiumProducts.twelveMonths,
    status: 'active',
    expiresAt: until ?? premiumUntil,
    autoRenew: autoRenew,
    isTrial: trial,
  ),
);

/// FakeRepo whose server confirms purchases (or refuses them).
class StoreRepo extends FakeRepo {
  StoreRepo() : super(syncs: false);
  final verified = <PurchaseProof>[];
  Object? verifyError;
  Completer<void>? verifyGate;
  Completer<void>? entitlementGate;

  /// Answers with what entitlementAnswer was when the call started (the account
  /// asking), after entitlementGate.
  @override
  Future<Entitlement> entitlement() async {
    final answer = entitlementAnswer;
    calls.add('entitlement');
    await entitlementGate?.future;
    return answer;
  }

  @override
  Future<Entitlement> verifyPurchase(PurchaseProof proof) async {
    verified.add(proof);
    await verifyGate?.future;
    if (verifyError != null) throw verifyError!;
    entitlementAnswer = premiumEnt();
    return entitlementAnswer;
  }

  @override
  Future<UserProfile> me() async => const UserProfile(id: 'user-42', isAnonymous: true, nativeLang: 'vi', level: 5, topics: [], onboarded: true);
}

Future<(ProviderContainer, FakeBilling, StoreRepo, LocalStore)> container({Map<String, Object> prefs = const {}}) async {
  SharedPreferences.setMockInitialValues(prefs);
  final local = LocalStore(await SharedPreferences.getInstance());
  final billing = FakeBilling();
  final repo = StoreRepo();
  final c = ProviderContainer(
    overrides: [
      localStoreProvider.overrideWithValue(local),
      authServiceProvider.overrideWithValue(FakeAuth()),
      repositoryProvider.overrideWithValue(repo),
      billingProvider.overrideWithValue(billing),
    ],
  );
  addTearDown(c.dispose);
  c.read(purchaseControllerProvider);
  return (c, billing, repo, local);
}

Future<void> settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  group('formatting', () {
    test('VND prices per month are rounded down to the hundred', () {
      expect(formatMoney(599000, 'VND'), '599.000đ');
      expect(monthlyPrice(StorePlan.listPrices.first), '49.900đ');
      expect(monthlyPrice(StorePlan.listPrices.last), '66.500đ');
      expect(formatMoney(4.99, 'USD'), 'USD 4.99');
    });

    test('the 12-month plan saves 25% against the 6-month plan', () {
      expect(savePercent(StorePlan.listPrices), 25);
      expect(savePercent([StorePlan.listPrices.first]), isNull);
    });

    test('dates are dd/MM/yyyy', () => expect(formatDate(DateTime(2026, 12, 5)), '05/12/2026'));

    test('each paywall entry point highlights its benefit', () {
      expect(benefitFor('Unlimited translations'), 0);
      expect(benefitFor('AI explain'), 1);
      expect(benefitFor('Unlimited saved words'), 2);
      expect(benefitFor('Export to PDF'), 2);
      expect(benefitFor('Watching the moment in the video'), 2);
      expect(benefitFor('Unlimited dictation'), 3);
      expect(benefitFor('Detailed stats'), 3);
      expect(benefitFor('Use on up to 3 devices'), 4);
      expect(benefitFor('The 7-day free trial'), isNull);
    });

    test('device names and last-seen labels', () {
      final now = DateTime(2026, 12, 18, 12);
      expect(lastSeenLabel(now.subtract(const Duration(minutes: 2)), now), 'Active now');
      expect(lastSeenLabel(now.subtract(const Duration(minutes: 20)), now), '20 minutes ago');
      expect(lastSeenLabel(now.subtract(const Duration(hours: 2)), now), '2 hours ago');
      expect(lastSeenLabel(now.subtract(const Duration(hours: 30)), now), 'yesterday');
      expect(lastSeenLabel(now.subtract(const Duration(days: 12)), now), '12 days ago');
      expect(DeviceIdentity.webName('chrome', 'MacIntel', 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) Chrome/120'), 'Chrome on Mac');
      expect(DeviceIdentity.webName('safari', 'iPhone', 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)'), 'Safari on iPhone');
      expect(DeviceIdentity.webName('edge', 'Win32', 'Mozilla/5.0 (Windows NT 10.0) Edg/120'), 'Edge on Windows');
    });
  });

  group('Entitlement', () {
    test('JSON round trip and ending soon', () {
      final e = premiumEnt(autoRenew: false, until: DateTime.now().add(const Duration(days: 7, hours: 1)));
      final back = Entitlement.fromJson(jsonDecode(jsonEncode(e.toJson())) as Map<String, dynamic>);
      expect(back.isPremium, isTrue);
      expect(back.subscription!.planName, '12-month plan');
      expect(back.subscription!.storeName, 'Google Play');
      expect(back.daysLeft(DateTime.now()), 8);
      expect(back.endingSoon(DateTime.now()), isTrue);
      expect(premiumEnt().endingSoon(DateTime.now()), isFalse, reason: 'renews by itself');
    });

    test('the server answer is parsed, device access included', () {
      final e = Entitlement.fromJson({
        'premium': false,
        'account_premium': true,
        'premium_until': '2027-01-01T00:00:00Z',
        'device': 'limit',
        'bonus_translations': 100,
      });
      expect(e.isPremium, isFalse);
      expect(e.hasAccountPremium, isTrue);
      expect(e.device, DeviceAccess.limit);
      expect(e.bonusTranslations, 100);
      expect(DeviceAccess.parse('nonsense'), DeviceAccess.free);
    });

    test('notifier: cached answer at start, expired cache is Free, refresh persists', () async {
      final cached = premiumEnt().toJson();
      var (c, _, repo, local) = await container(prefs: {'entitlement': jsonEncode(cached)});
      expect(c.read(entitlementProvider).isPremium, isTrue, reason: 'offline start keeps Premium');

      final expired = premiumEnt(until: DateTime.now().subtract(const Duration(days: 1))).toJson();
      (c, _, repo, local) = await container(prefs: {'entitlement': jsonEncode(expired)});
      expect(c.read(entitlementProvider).isPremium, isFalse);

      repo.entitlementAnswer = premiumEnt();
      await c.read(entitlementProvider.notifier).refresh();
      expect(c.read(entitlementProvider).isPremium, isTrue);
      expect(local.entitlement?['premium'], isTrue);

      // Resume within the interval: no new call. Concurrent refreshes share one call.
      repo.calls.clear();
      await c.read(entitlementProvider.notifier).refresh(minInterval: const Duration(minutes: 1));
      expect(repo.calls, isEmpty);
      final n = c.read(entitlementProvider.notifier);
      await Future.wait([n.refresh(), n.refresh()]);
      expect(repo.calls.where((x) => x == 'entitlement'), hasLength(1));

      // Offline: keeps what it knows.
      repo.offline = true;
      await n.refresh();
      expect(c.read(entitlementProvider).isPremium, isTrue);

      await n.reset();
      expect(c.read(entitlementProvider).isPremium, isFalse);
      expect(local.entitlement, isNull);
    });

    test('a refresh started before sign-out does not apply the previous account', () async {
      final (c, _, repo, local) = await container();
      final n = c.read(entitlementProvider.notifier);
      repo.entitlementAnswer = premiumEnt();
      final gate = repo.entitlementGate = Completer<void>();
      final old = n.refresh(); // the Premium account's answer, still on its way
      await settle();
      await n.reset(); // signed out: now a guest
      repo.entitlementAnswer = Entitlement.free;
      final fresh = n.refresh();
      gate.complete();
      await Future.wait([old, fresh]);
      expect(repo.calls.where((x) => x == 'entitlement'), hasLength(2), reason: 'the new account asks again');
      expect(c.read(entitlementProvider).isPremium, isFalse);
      expect(local.entitlement?['premium'], isNot(true));
    });
  });

  group('PurchaseController', () {
    test('a purchase is finished only after the server confirmed it', () async {
      final (c, billing, repo, _) = await container();
      final gate = repo.verifyGate = Completer<void>();
      billing.onBuy = (p) => [purchased('tok-1')];
      final ctrl = c.read(purchaseControllerProvider.notifier);
      await ctrl.loadPlans();
      expect(c.read(purchaseControllerProvider).storeReady, isTrue);
      expect(c.read(purchaseControllerProvider).plans.first.price, '599.000 ₫');

      await ctrl.buy(c.read(purchaseControllerProvider).plans.first);
      expect(billing.bought.single, (PremiumProducts.twelveMonths, 'user-42'), reason: 'tied to the account');
      await settle();
      expect(c.read(purchaseControllerProvider).phase, PurchasePhase.verifying);
      expect(billing.finished, isEmpty, reason: 'not before the server answered');

      gate.complete();
      await settle();
      expect(repo.verified.single, isA<GooglePurchaseProof>());
      expect(billing.finished, hasLength(1));
      expect(c.read(purchaseControllerProvider).phase, PurchasePhase.success);
      expect(c.read(entitlementProvider).isPremium, isTrue);
    });

    test('a purchase of another account is finished with a message; server trouble keeps it', () async {
      final (c, billing, repo, _) = await container();
      repo.verifyError = const PurchaseRejectedException(PurchaseRejection.ownedElsewhere);
      billing.ctrl.add([applePurchased('jws-2')]);
      await settle();
      expect(billing.finished, hasLength(1), reason: 'App Store: a verdict about that transaction finishes it');
      expect(c.read(purchaseControllerProvider).message, contains('another Solo Tube account'));

      repo.verifyError = const PurchaseRejectedException(PurchaseRejection.unavailable);
      billing.ctrl.add([purchased('tok-3')]);
      await settle();
      expect(billing.finished, hasLength(1), reason: 'delivered again at the next launch');

      repo.verifyError = offlineError();
      billing.ctrl.add([purchased('tok-4')]);
      await settle();
      expect(billing.finished, hasLength(1));
      expect(c.read(purchaseControllerProvider).message, contains('next time you open the app'));
      expect(c.read(entitlementProvider).isPremium, isFalse);
    });

    test('Google Play: only a purchase the server linked is acknowledged', () async {
      // Acknowledging on Play is final: an unacknowledged purchase is refunded after 3
      // days, which is right for any purchase Solo Tube could not link to an account.
      final (c, billing, repo, _) = await container();
      for (final reason in PurchaseRejection.values) {
        repo.verifyError = PurchaseRejectedException(reason);
        billing.ctrl.add([purchased('tok-${reason.name}')]);
        await settle();
        expect(billing.finished, isEmpty, reason: '$reason');
      }
      repo.verifyError = const PurchaseRejectedException(PurchaseRejection.invalid);
      billing.ctrl.add([applePurchased('forged')]);
      await settle();
      expect(billing.finished, hasLength(1), reason: 'App Store: an invalid transaction is finished');
      repo.verifyError = const PurchaseRejectedException(PurchaseRejection.unavailable);
      billing.ctrl.add([applePurchased('later')]);
      await settle();
      expect(billing.finished, hasLength(1), reason: 'server not ready: kept for a later launch');
      expect(c.read(purchaseControllerProvider).message, contains('safe'));
    });

    test('purchases the store still holds from an earlier launch are confirmed quietly', () async {
      final (c, billing, repo, _) = await container();
      billing.pending = [purchased('tok-old'), const StorePurchase(status: StoreStatus.pending, productId: PremiumProducts.sixMonths, needsFinish: true)];
      final ctrl = c.read(purchaseControllerProvider.notifier);
      await ctrl.syncPending();
      expect(repo.verified.map((p) => (p as GooglePurchaseProof).purchaseToken), ['tok-old'], reason: 'only paid purchases');
      expect(billing.finished, hasLength(1));
      expect(c.read(entitlementProvider).isPremium, isTrue);
      // Server unreachable: no message for a check the learner did not start.
      repo.verified.clear();
      billing.pending = [purchased('tok-old2')];
      repo.verifyError = offlineError();
      await ctrl.syncPending();
      expect(repo.verified, hasLength(1));
      expect(c.read(purchaseControllerProvider).message, isNull);
      expect(c.read(purchaseControllerProvider).phase, PurchasePhase.success);
    });

    test('pending, cancelled and failed purchases', () async {
      final (c, billing, _, _) = await container();
      final ctrl = c.read(purchaseControllerProvider.notifier);
      await ctrl.loadPlans();
      billing.onBuy = (p) => [StorePurchase(status: StoreStatus.pending, productId: p.productId)];
      await ctrl.buy(c.read(purchaseControllerProvider).plans.last);
      await settle();
      expect(c.read(purchaseControllerProvider).phase, PurchasePhase.pending);
      expect(c.read(purchaseControllerProvider).message, contains('pending'));

      billing.ctrl.add([const StorePurchase(status: StoreStatus.canceled, productId: PremiumProducts.sixMonths, needsFinish: true)]);
      await settle();
      expect(c.read(purchaseControllerProvider).phase, PurchasePhase.idle);
      expect(billing.finished, hasLength(1));

      billing.ctrl.add([const StorePurchase(status: StoreStatus.error, productId: PremiumProducts.sixMonths, error: 'x')]);
      await settle();
      expect(c.read(purchaseControllerProvider).message, contains('didn’t go through'));
    });

    test('the store is unavailable: a clear message and Try again', () async {
      final (c, billing, _, _) = await container();
      billing.storeAvailable = false;
      await c.read(purchaseControllerProvider.notifier).loadPlans();
      expect(c.read(purchaseControllerProvider).storeReady, isFalse);
      expect(c.read(purchaseControllerProvider).message, contains('store isn’t available'));
    });

    testWidgets('restore: found purchases are confirmed; none found says so', (tester) async {
      late ProviderContainer c;
      late FakeBilling billing;
      late StoreRepo repo;
      await tester.runAsync(() async => (c, billing, repo, _) = await container());
      billing.onRestore = () => [purchased('tok-r', status: StoreStatus.restored)];
      final ctrl = c.read(purchaseControllerProvider.notifier);
      await tester.runAsync(ctrl.restore);
      await tester.runAsync(settle);
      expect(repo.verified, hasLength(1));
      expect(c.read(entitlementProvider).isPremium, isTrue);

      billing.onRestore = null;
      final done = ctrl.restore();
      await tester.pump(const Duration(seconds: 11));
      await done;
      expect(c.read(purchaseControllerProvider).message, 'No Premium purchase was found for this store account.');
    });
  });

  group('store failures', () {
    test('plans that fail to load, a purchase that cannot start and a failed restore each say so', () async {
      final (c, billing, _, _) = await container();
      final ctrl = c.read(purchaseControllerProvider.notifier);
      billing.plansError = Exception('network');
      await ctrl.loadPlans();
      expect(c.read(purchaseControllerProvider).storeReady, isFalse);
      expect(c.read(purchaseControllerProvider).message, 'Plans couldn’t be loaded from the store. Check your connection and try again.');

      billing.buyError = Exception('sheet');
      await ctrl.buy(billing.storePlans.first);
      expect(c.read(purchaseControllerProvider).phase, PurchasePhase.idle);
      expect(c.read(purchaseControllerProvider).message, 'The purchase couldn’t start. Try again.');

      billing.restoreError = Exception('network');
      await ctrl.restore();
      expect(c.read(purchaseControllerProvider).phase, PurchasePhase.idle);
      expect(c.read(purchaseControllerProvider).message, 'Purchases couldn’t be restored. Check your connection and try again.');
    });

    test('the app sells through the platform store only where there is one', () {
      addTearDown(AppPlatform.reset);
      final c = ProviderContainer();
      addTearDown(c.dispose);
      expect(c.read(billingProvider), isA<NoBilling>(), reason: 'flutter test: no store plugin');
      AppPlatform.hasStore = true;
      // A platform without a store plugin, so nothing reaches a channel.
      debugDefaultTargetPlatformOverride = TargetPlatform.fuchsia;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final c2 = ProviderContainer();
      addTearDown(c2.dispose);
      expect(c2.read(billingProvider), isA<InAppBilling>());
    });
  });

  group('Premium screen', () {
    final now = DateTime(2026, 12, 18, 9);

    testWidgets('web / static: list prices, highlight, and buying in the app explained', (tester) async {
      await pumpApp(tester, location: '/premium?feature=AI%20explain', now: now);
      expect(find.text('Understand every word you hear'), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('premium-highlight')), matching: find.textContaining('AI explain')), findsOneWidget);
      expect(find.text('599.000đ'), findsOneWidget);
      expect(find.text('49.900đ a month'), findsOneWidget);
      expect(find.text('SAVE 25%'), findsOneWidget);
      expect(find.text('7 days free, then 599.000đ for 12 months'), findsOneWidget);
      // Said up front, before any tap: there is no store on the web.
      expect(find.byKey(const ValueKey('premium-web-note')), findsOneWidget);
      expect(find.textContaining('On the web, Premium is bought in the Solo Tube app for iPhone, iPad or Android'), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('premium-cta')), matching: find.text('Get Premium in the app')), findsOneWidget);
      expect(find.text('Start 7-day free trial'), findsNothing);
      expect(find.text('Restore in the app'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('plan-${PremiumProducts.sixMonths}')));
      await tester.pumpAndSettle();
      expect(find.text('7 days free, then 399.000đ for 6 months'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('premium-cta')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('premium-in-app-sheet')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('premium-in-app-sheet')), matching: find.text('Get Premium in the app')), findsOneWidget);
      // The stores, not yet published in this build: shown, disabled, "Coming soon".
      expect(find.descendant(of: find.byKey(const ValueKey('premium-in-app-sheet')), matching: find.byType(StoreButtons)), findsOneWidget);
      expect(find.text('Coming soon'), findsNWidgets(2));
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Restore in the app'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Restore in the app'));
      await tester.pumpAndSettle();
      expect(find.descendant(of: find.byKey(const ValueKey('premium-in-app-sheet')), matching: find.text('Restore in the app')), findsOneWidget);
    });

    testWidgets('the whole paywall fits or scrolls on a 390x844 phone', (tester) async {
      await pumpApp(tester, location: '/premium', now: now, light: true);
      await tester.ensureVisible(find.text('Privacy'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.getRect(find.byKey(const ValueKey('premium-cta'))).bottom, lessThanOrEqualTo(844));
    });

    testWidgets('scrolling never passes the page under the close button (review #27)', (tester) async {
      await pumpApp(tester, location: '/premium', now: now);
      tester.view.physicalSize = const Size(320 * 3, 568 * 3);
      await tester.pumpAndSettle();
      final close = tester.getRect(find.byKey(const ValueKey('premium-close')));
      await tester.drag(find.byType(SingleChildScrollView).first, const Offset(0, -150));
      await tester.pumpAndSettle();
      final viewport = tester.getRect(find.byType(SingleChildScrollView).first);
      expect(viewport.top, greaterThanOrEqualTo(close.bottom), reason: 'the scrolling page is clipped below the close bar');
    });

    group('guests sign in before buying (review #30)', () {
      const account = AuthState(AuthKind.account, uid: 'u-42', email: 'lan@example.com');

      testWidgets('Google in the sheet, then the purchase goes on', (tester) async {
        final billing = FakeBilling()..onBuy = (p) => [purchased('tok-g')];
        final auth = FakeAuth()
          ..offersGoogle = true
          ..googleAccount = account;
        await pumpApp(tester, location: '/premium', now: now, repo: StoreRepo(), auth: auth, overrides: [billingProvider.overrideWithValue(billing)]);
        await tester.tap(find.byKey(const ValueKey('premium-cta')));
        await tester.pumpAndSettle();
        expect(find.text('Sign in to start Premium'), findsOneWidget);
        expect(billing.bought, isEmpty, reason: 'no store sheet for a guest');

        await tester.tap(find.text('Continue with Google'));
        await tester.pumpAndSettle();
        expect(billing.bought.single.$1, PremiumProducts.twelveMonths);
        expect(find.text('Welcome to Premium'), findsOneWidget);
      });

      testWidgets('Not now: nothing is bought', (tester) async {
        final billing = FakeBilling();
        await pumpApp(tester, location: '/premium', now: now, repo: StoreRepo(), auth: FakeAuth()..offersGoogle = true, overrides: [billingProvider.overrideWithValue(billing)]);
        await tester.tap(find.byKey(const ValueKey('premium-cta')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Not now'));
        await tester.pumpAndSettle();
        expect(billing.bought, isEmpty);
        expect(find.byKey(const ValueKey('premium-cta')), findsOneWidget, reason: 'still on the paywall');
      });

      testWidgets('email: off to sign in, and back to this plan afterwards', (tester) async {
        final billing = FakeBilling();
        final h = await pumpApp(
          tester,
          location: '/premium?feature=AI%20explain',
          now: now,
          repo: StoreRepo(),
          auth: FakeAuth()..offersEmail = true,
          overrides: [billingProvider.overrideWithValue(billing)],
        );
        await tester.tap(find.text('6 months'));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('premium-cta')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Continue with email'));
        await tester.pumpAndSettle();
        expect(find.text('route:signin'), findsOneWidget);
        expect(billing.bought, isEmpty);
        final back = Uri.parse(h.container.read(onboardingGateProvider).takePending());
        expect(back.path, '/premium');
        expect(back.queryParameters, {'feature': 'AI explain', 'buy': PremiumProducts.sixMonths});
      });

      testWidgets('back from sign-in with ?buy=: the chosen plan’s purchase starts once', (tester) async {
        final billing = FakeBilling()..onBuy = (p) => [purchased('tok-r')];
        await pumpApp(
          tester,
          location: '/premium?buy=${PremiumProducts.sixMonths}',
          now: now,
          repo: StoreRepo(),
          auth: FakeAuth(state: account)..offersEmail = true,
          overrides: [billingProvider.overrideWithValue(billing)],
        );
        await tester.pumpAndSettle();
        expect(billing.bought.map((b) => b.$1), [PremiumProducts.sixMonths]);
      });

      testWidgets('?buy= for a guest does nothing by itself', (tester) async {
        final billing = FakeBilling();
        await pumpApp(
          tester,
          location: '/premium?buy=${PremiumProducts.sixMonths}',
          now: now,
          repo: StoreRepo(),
          auth: FakeAuth()..offersEmail = true,
          overrides: [billingProvider.overrideWithValue(billing)],
        );
        await tester.pumpAndSettle();
        expect(billing.bought, isEmpty);
      });

      testWidgets('signed in: straight to the store', (tester) async {
        final billing = FakeBilling()..onBuy = (p) => [purchased('tok-s')];
        await pumpApp(tester, location: '/premium', now: now, repo: StoreRepo(), auth: FakeAuth(state: account)..offersGoogle = true, overrides: [billingProvider.overrideWithValue(billing)]);
        await tester.tap(find.byKey(const ValueKey('premium-cta')));
        await tester.pumpAndSettle();
        expect(find.text('Sign in to start Premium'), findsNothing);
        expect(billing.bought, hasLength(1));
      });
    });

    testWidgets('store purchase from the screen turns Premium on', (tester) async {
      final billing = FakeBilling()..onBuy = (p) => [purchased('tok-ui')];
      final repo = StoreRepo();
      await pumpApp(tester, location: '/premium', now: now, repo: repo, overrides: [billingProvider.overrideWithValue(billing)]);
      expect(find.text('Start 7-day free trial'), findsOneWidget);
      expect(find.byKey(const ValueKey('premium-web-note')), findsNothing, reason: 'the store is here');
      expect(find.text('Restore purchase'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('premium-cta')));
      await tester.pumpAndSettle();
      expect(billing.bought.single.$1, PremiumProducts.twelveMonths);
      expect(find.text('Welcome to Premium'), findsOneWidget);
      expect(find.textContaining('renews on 18/12/2027'), findsOneWidget);
      expect(billing.finished, hasLength(1));
    });

    testWidgets('Premium on the account but not this device: the CTA opens the device limit', (tester) async {
      final repo = FakeRepo()
        ..entitlementAnswer = Entitlement(isPremium: false, accountPremium: true, premiumUntil: premiumUntil, device: DeviceAccess.limit)
        ..deviceList = DeviceList(
          devices: [
            for (final (id, name) in [('a', 'Galaxy S23'), ('b', 'Chrome on Windows'), ('c', 'iPad Air')])
              PremiumDevice(id: id, platform: id == 'b' ? 'web' : 'android', name: name, lastSeen: now.subtract(const Duration(days: 1))),
          ],
          max: 3,
          removalsLeft: 3,
          thisDevice: DeviceAccess.limit,
        );
      await pumpApp(tester, location: '/premium', now: now, repo: repo);
      await tester.pumpAndSettle();
      expect(find.text('Use Premium on this device'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('premium-cta')));
      await tester.pumpAndSettle();
      expect(find.text('Premium is already on 3 devices'), findsOneWidget);
    });

    testWidgets('a Premium learner sees the plan and the way to devices', (tester) async {
      final repo = FakeRepo()..entitlementAnswer = premiumEnt(autoRenew: false);
      await pumpApp(tester, location: '/premium', now: now, repo: repo);
      await tester.pumpAndSettle();
      expect(find.text('You’re Premium'), findsOneWidget);
      expect(find.text('Your 12-month plan ends on 18/12/2027. It won’t renew.'), findsOneWidget);
      await tester.tap(find.text('Devices'));
      await tester.pumpAndSettle();
      expect(find.byType(DevicesScreen), findsOneWidget);
    });

    testWidgets('a store test purchase (App Review, TestFlight) says so', (tester) async {
      final e = premiumEnt(autoRenew: false).toJson();
      (e['subscription'] as Map<String, dynamic>)['sandbox'] = true;
      final ent = Entitlement.fromJson(jsonDecode(jsonEncode(e)) as Map<String, dynamic>);
      expect(ent.subscription!.sandbox, isTrue);
      expect(Entitlement.fromJson(premiumEnt().toJson()).subscription!.sandbox, isFalse);
      final repo = FakeRepo()..entitlementAnswer = ent;
      await pumpApp(tester, location: '/premium', now: now, repo: repo);
      await tester.pumpAndSettle();
      expect(find.text('Your 12-month plan ends on 18/12/2027. It won’t renew. This is a store test purchase.'), findsOneWidget);
    });

    testWidgets('a purchase that cannot start is said and felt (a haptic tap)', (tester) async {
      final haptics = <Object?>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate') haptics.add(call.arguments);
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final billing = FakeBilling()..buyError = Exception('sheet');
      await pumpApp(tester, location: '/premium', now: now, repo: StoreRepo(), overrides: [billingProvider.overrideWithValue(billing)]);
      await tester.tap(find.byKey(const ValueKey('premium-cta')));
      await tester.pumpAndSettle();
      expect(find.text('The purchase couldn’t start. Try again.'), findsOneWidget);
      expect(haptics.last, 'HapticFeedbackType.mediumImpact', reason: 'the CTA itself taps lightly');
    });

    testWidgets('Premium without a store plan (an invite bonus) says how long it lasts', (tester) async {
      final repo = FakeRepo()..entitlementAnswer = Entitlement(isPremium: true, accountPremium: true, premiumUntil: premiumUntil, device: DeviceAccess.ok);
      await pumpApp(tester, location: '/premium', now: now, repo: repo);
      expect(find.text('Premium until 18/12/2027.'), findsOneWidget);
      expect(find.text('Manage subscription'), findsNothing);
    });

    testWidgets('Premium with no end date is simply on', (tester) async {
      final repo = FakeRepo()..entitlementAnswer = const Entitlement(isPremium: true, accountPremium: true, device: DeviceAccess.ok);
      await pumpApp(tester, location: '/premium', now: now, repo: repo);
      expect(find.text('Premium is on for this account.'), findsOneWidget);
    });

    testWidgets('a free trial says when the plan starts, and whether it was cancelled', (tester) async {
      final repo = FakeRepo()..entitlementAnswer = premiumEnt(trial: true);
      await pumpApp(tester, location: '/premium', now: now, repo: repo);
      expect(find.text('Free trial until 18/12/2027. Then your 12-month plan starts.'), findsOneWidget);
    });

    testWidgets('a cancelled trial says the plan will not start', (tester) async {
      final repo = FakeRepo()..entitlementAnswer = premiumEnt(trial: true, autoRenew: false);
      await pumpApp(tester, location: '/premium', now: now, repo: repo);
      expect(find.text('Free trial until 18/12/2027. Then your 12-month plan starts unless you cancelled it.'), findsOneWidget);
    });

    testWidgets('Manage subscription opens the store the plan was bought in', (tester) async {
      final launcher = useFakeUrlLauncher();
      final repo = FakeRepo()..entitlementAnswer = premiumEnt();
      await pumpApp(tester, location: '/premium', now: now, repo: repo);
      await tester.scrollUntilVisible(find.text('Manage subscription'), 200);
      await tester.tap(find.text('Manage subscription'));
      await tester.pumpAndSettle();
      expect(launcher.opened.single.$1,
          'https://play.google.com/store/account/subscriptions?sku=${PremiumProducts.twelveMonths}&package=${AppConfig.androidPackage}');
      expect(launcher.opened.single.$2, PreferredLaunchMode.externalApplication);
      // A launcher that fails leaves the page as it is.
      launcher.error = Exception('no browser');
      await tester.tap(find.text('Manage subscription'));
      await tester.pumpAndSettle();
      expect(find.text('You’re Premium'), findsOneWidget);
    });

    test('an App Store plan is managed in the App Store', () {
      const s = SubscriptionInfo(platform: 'apple', productId: PremiumProducts.sixMonths, status: 'active');
      expect(manageSubscriptionUrl(s).toString(), 'https://apps.apple.com/account/subscriptions');
    });
  });
}
