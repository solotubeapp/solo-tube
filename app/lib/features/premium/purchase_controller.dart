import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config.dart';
import '../../core/entitlements.dart';
import '../../core/providers.dart';
import '../../models/premium.dart';
import 'billing.dart';
import '../../core/platform/app_platform.dart';

/// The store on this platform: App Store / Google Play in the iOS and Android apps,
/// none on the web and in the static preview (purchases happen in the app there).
final billingProvider = Provider<Billing>((ref) {
  final mobile = !AppPlatform.isWeb && (defaultTargetPlatform == TargetPlatform.iOS || defaultTargetPlatform == TargetPlatform.android);
  // Widget tests run as "Android" without the store plugin: they use a fake Billing.
  if (!mobile || AppConfig.isStatic || Platform.environment.containsKey('FLUTTER_TEST')) return const NoBilling();
  return InAppBilling();
});

enum PurchasePhase {
  /// Plans shown, nothing going on.
  idle,

  /// The store sheet is open.
  purchasing,

  /// The store is waiting for the payment (Ask to Buy, pending payment method).
  pending,

  /// The server is confirming a purchase with the store.
  verifying,

  /// Looking for earlier purchases.
  restoring,

  /// Premium is on.
  success,
}

@immutable
class PurchaseState {
  const PurchaseState({required this.plans, this.phase = PurchasePhase.idle, this.storeReady = false, this.message, this.loading = false});

  /// The plans with the store's prices (the list prices until the store answers).
  final List<StorePlan> plans;
  final PurchasePhase phase;

  /// The store answered with these plans and purchases can start.
  final bool storeReady;

  /// The last problem or note to show ("Payment is pending", an error).
  final String? message;
  final bool loading;

  bool get busy => phase == PurchasePhase.purchasing || phase == PurchasePhase.verifying || phase == PurchasePhase.restoring;

  PurchaseState copyWith({List<StorePlan>? plans, PurchasePhase? phase, bool? storeReady, String? message, bool clearMessage = false, bool? loading}) =>
      PurchaseState(
        plans: plans ?? this.plans,
        phase: phase ?? this.phase,
        storeReady: storeReady ?? this.storeReady,
        message: clearMessage ? null : (message ?? this.message),
        loading: loading ?? this.loading,
      );
}

/// Purchases and restores. Listens to the store from app start (main reads it), so a
/// purchase that completes while the app was closed, a renewal bought on another
/// device or an unfinished transaction from an earlier launch is confirmed with the
/// server too; [syncPending] picks up the Play purchases the stream does not deliver
/// again. A store transaction is finished only after the server confirmed it (App
/// Store: or gave a verdict about that very purchase); otherwise the store keeps it
/// and it is sent again at the next launch.
class PurchaseController extends Notifier<PurchaseState> {
  StreamSubscription<List<StorePurchase>>? _sub;
  final _verifying = <String>{};
  Completer<void>? _restoreSeen;
  String? _accountId;
  DateTime? _lastSync;

  Billing get _billing => ref.read(billingProvider);

  @override
  PurchaseState build() {
    final billing = ref.watch(billingProvider);
    _sub = billing.updates.listen(_onUpdates, onError: (Object _) {});
    ref.onDispose(() => _sub?.cancel());
    return const PurchaseState(plans: StorePlan.listPrices);
  }

  /// Loads the store's plans and prices (the Premium screen calls it when it opens).
  Future<void> loadPlans() async {
    if (!_billing.supported || state.loading) return;
    state = state.copyWith(loading: true);
    try {
      if (!await _billing.available()) {
        state = state.copyWith(
          loading: false,
          storeReady: false,
          message: 'The store isn’t available right now. Check that you’re signed in to the store and try again.',
        );
        return;
      }
      final plans = await _billing.plans();
      state = state.copyWith(loading: false, plans: plans.isEmpty ? null : plans, storeReady: plans.isNotEmpty, clearMessage: plans.isNotEmpty);
      if (plans.isEmpty) state = state.copyWith(message: 'Plans couldn’t be loaded from the store. Try again later.');
    } catch (_) {
      state = state.copyWith(loading: false, storeReady: false, message: 'Plans couldn’t be loaded from the store. Check your connection and try again.');
    }
  }

  /// The server's id of this account: the store ties the purchase to it.
  Future<String?> _account() async {
    if (_accountId != null) return _accountId;
    try {
      await ref.read(authServiceProvider).ensureGuest();
      final me = await ref.read(repositoryProvider).me();
      _accountId = me.id.isEmpty ? null : me.id;
    } catch (_) {}
    return _accountId;
  }

  /// Signing in or out changes the account purchases belong to.
  void accountChanged() => _accountId = null;

  Future<void> buy(StorePlan plan) async {
    if (state.busy || !_billing.supported) return;
    state = state.copyWith(phase: PurchasePhase.purchasing, clearMessage: true);
    try {
      await _billing.buy(plan, accountId: await _account());
    } catch (e) {
      state = state.copyWith(phase: PurchasePhase.idle, message: 'The purchase couldn’t start. Try again.');
    }
  }

  /// Restore purchase: the store sends the account's active purchases again.
  Future<void> restore() async {
    if (state.busy || !_billing.supported) return;
    state = state.copyWith(phase: PurchasePhase.restoring, clearMessage: true);
    final seen = _restoreSeen = Completer<void>();
    try {
      await _billing.restore();
      await seen.future.timeout(const Duration(seconds: 10));
    } on TimeoutException {
      if (state.phase == PurchasePhase.restoring) {
        state = state.copyWith(phase: PurchasePhase.idle, message: 'No Premium purchase was found for this store account.');
      }
    } catch (_) {
      state = state.copyWith(phase: PurchasePhase.idle, message: 'Purchases couldn’t be restored. Check your connection and try again.');
    } finally {
      _restoreSeen = null;
    }
  }

  void clearMessage() => state = state.copyWith(clearMessage: true);

  /// Sends the server the paid purchases the store still holds unfinished (Google Play:
  /// bought while the server could not be reached; Play refunds them after 3 days if
  /// they are never acknowledged). Quiet: it runs at launch and on resume, so it shows
  /// no progress and no error of its own. [minInterval] skips it when the last one was
  /// that recent (app resume).
  Future<void> syncPending({Duration minInterval = Duration.zero}) async {
    final last = _lastSync;
    if (!_billing.supported || (last != null && DateTime.now().difference(last) < minInterval)) return;
    _lastSync = DateTime.now();
    final List<StorePurchase> list;
    try {
      list = await _billing.pendingPurchases();
    } catch (_) {
      return; // the store is not reachable now: next launch
    }
    for (final p in list) {
      if (p.status == StoreStatus.purchased && PremiumProducts.all.contains(p.productId)) await _verify(p, quiet: true);
    }
  }

  Future<void> _onUpdates(List<StorePurchase> list) async {
    for (final p in list) {
      if (!PremiumProducts.all.contains(p.productId) && p.status != StoreStatus.error) continue;
      switch (p.status) {
        case StoreStatus.pending:
          state = state.copyWith(phase: PurchasePhase.pending, message: 'Payment is pending. Premium turns on as soon as the store confirms it.');
        case StoreStatus.canceled:
          await _finish(p);
          if (state.phase == PurchasePhase.purchasing || state.phase == PurchasePhase.pending) {
            state = state.copyWith(phase: PurchasePhase.idle, clearMessage: true);
          }
        case StoreStatus.error:
          await _finish(p);
          state = state.copyWith(phase: PurchasePhase.idle, message: 'The purchase didn’t go through. You haven’t been charged.');
        case StoreStatus.purchased || StoreStatus.restored:
          final c = _restoreSeen;
          if (c != null && !c.isCompleted) c.complete();
          await _verify(p);
      }
    }
  }

  Future<void> _verify(StorePurchase p, {bool quiet = false}) async {
    final proof = p.proof;
    if (proof == null) return;
    final key = switch (proof) {
      ApplePurchaseProof(:final signedTransaction) => signedTransaction,
      GooglePurchaseProof(:final purchaseToken) => purchaseToken,
    };
    if (!_verifying.add(key)) return;
    final visible = !quiet && state.phase != PurchasePhase.idle && state.phase != PurchasePhase.success;
    if (visible) state = state.copyWith(phase: PurchasePhase.verifying, clearMessage: true);
    try {
      final e = await ref.read(repositoryProvider).verifyPurchase(proof);
      await ref.read(entitlementProvider.notifier).apply(e);
      await _finish(p);
      if (!quiet || e.hasAccountPremium) {
        state = state.copyWith(phase: e.hasAccountPremium ? PurchasePhase.success : PurchasePhase.idle, clearMessage: true);
      }
    } on PurchaseRejectedException catch (r) {
      // A verdict about this purchase (another account's, not a valid one): on the App
      // Store finish it so StoreKit stops delivering it. On Google Play finishing means
      // acknowledging, which keeps the learner's money: only a purchase the server
      // linked is acknowledged (it acknowledges itself what it links to another
      // account), the rest Play refunds. "Unavailable" (the server is not set up for
      // it yet) keeps it for a later launch everywhere.
      if (r.reason != PurchaseRejection.unavailable && proof is ApplePurchaseProof) await _finish(p);
      if (!quiet || r.reason == PurchaseRejection.ownedElsewhere) state = state.copyWith(phase: PurchasePhase.idle, message: r.message);
    } catch (_) {
      if (!quiet) {
        state = state.copyWith(
          phase: PurchasePhase.idle,
          message: 'Couldn’t reach Solo Tube to confirm your purchase. It’s safe: it will be confirmed the next time you open the app.',
        );
      }
    } finally {
      _verifying.remove(key);
    }
  }

  Future<void> _finish(StorePurchase p) async {
    if (!p.needsFinish) return;
    try {
      await _billing.finish(p);
    } catch (_) {}
  }
}

final purchaseControllerProvider = NotifierProvider<PurchaseController, PurchaseState>(PurchaseController.new);
