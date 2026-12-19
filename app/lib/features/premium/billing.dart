import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_android/in_app_purchase_android.dart';
import 'package:in_app_purchase_storekit/in_app_purchase_storekit.dart';
import 'package:in_app_purchase_storekit/store_kit_2_wrappers.dart';

import '../../models/premium.dart';

/// Product ids of the two Premium plans (auto-renewable subscriptions, one group).
/// Overridable per build: --dart-define=IAP_PRODUCT_6M=... / IAP_PRODUCT_12M=...
abstract final class PremiumProducts {
  static const sixMonths = String.fromEnvironment('IAP_PRODUCT_6M', defaultValue: 'solotube.premium.6m');
  static const twelveMonths = String.fromEnvironment('IAP_PRODUCT_12M', defaultValue: 'solotube.premium.12m');
  static const all = {twelveMonths, sixMonths};

  static int monthsOf(String id) => id == sixMonths ? 6 : 12;
}

/// A Premium plan as the store sells it to this learner.
class StorePlan {
  const StorePlan({
    required this.productId,
    required this.months,
    required this.price,
    required this.rawPrice,
    required this.currencyCode,
    this.freeTrial = true,
    this.details,
    this.offerToken,
  });

  final String productId;
  final int months;

  /// The renewing price as the store formats it ("599.000 ₫").
  final String price;
  final double rawPrice;
  final String currencyCode;

  /// The 7-day free trial is offered to this learner (stores only offer it once).
  final bool freeTrial;

  /// The store's product (null for the list prices shown without a store).
  final ProductDetails? details;

  /// Google Play: the offer to buy (the free-trial offer when there is one).
  final String? offerToken;

  /// The list prices (plan decision): shown on the web and until the store answers.
  static const listPrices = [
    StorePlan(productId: PremiumProducts.twelveMonths, months: 12, price: '599.000đ', rawPrice: 599000, currencyCode: 'VND'),
    StorePlan(productId: PremiumProducts.sixMonths, months: 6, price: '399.000đ', rawPrice: 399000, currencyCode: 'VND'),
  ];
}

/// What the store reported about a purchase.
enum StoreStatus { pending, purchased, restored, canceled, error }

class StorePurchase {
  const StorePurchase({required this.status, required this.productId, this.proof, this.error, this.needsFinish = false, this.native});
  final StoreStatus status;
  final String productId;

  /// What the server verifies (purchased / restored only).
  final PurchaseProof? proof;
  final String? error;

  /// The store waits for the app to finish (complete) this transaction.
  final bool needsFinish;
  final Object? native;
}

/// The store, behind an interface so the app and its tests do not depend on a device.
abstract interface class Billing {
  /// False where in-app purchase does not exist (web, desktop, the static preview).
  bool get supported;

  /// Every purchase update the store sends, from app start on (purchases, renewals
  /// bought elsewhere, unfinished transactions from an earlier launch, restores).
  Stream<List<StorePurchase>> get updates;

  /// The store is reachable and purchases are allowed on this device.
  Future<bool> available();

  /// The plans with this learner's prices, most expensive first.
  Future<List<StorePlan>> plans();

  /// Starts the store's purchase sheet. [accountId] (the server user id) ties the
  /// purchase to the account (appAccountToken / obfuscatedAccountId).
  Future<void> buy(StorePlan plan, {String? accountId});

  /// Asks the store to send every purchase of this store account again.
  Future<void> restore();

  /// Paid purchases the store still waits to have finished, found without any store UI.
  /// Google Play only delivers them again when asked (and refunds a purchase that is
  /// not acknowledged within 3 days); the App Store redelivers unfinished transactions
  /// on [updates] by itself at every launch, so it answers none.
  Future<List<StorePurchase>> pendingPurchases();

  /// Tells the store the purchase is delivered. Only after the server confirmed it.
  Future<void> finish(StorePurchase purchase);
}

/// No store here: the web and the static preview.
class NoBilling implements Billing {
  const NoBilling();
  @override
  bool get supported => false;
  @override
  Stream<List<StorePurchase>> get updates => const Stream.empty();
  @override
  Future<bool> available() async => false;
  @override
  Future<List<StorePlan>> plans() async => StorePlan.listPrices;
  @override
  Future<void> buy(StorePlan plan, {String? accountId}) async => throw UnsupportedError('in-app purchase');
  @override
  Future<void> restore() async {}
  @override
  Future<List<StorePurchase>> pendingPurchases() async => const [];
  @override
  Future<void> finish(StorePurchase purchase) async {}
}

/// App Store (StoreKit 2) and Google Play Billing through the official plugin.
class InAppBilling implements Billing {
  InAppBilling([InAppPurchase? iap, @visibleForTesting Future<bool> Function(String productId)? introEligible])
    : _iap = iap ?? InAppPurchase.instance,
      _introEligible = introEligible ?? SK2Product.isIntroductoryOfferEligible;
  final InAppPurchase _iap;

  /// StoreKit 2: whether the learner can still get the free trial of a product.
  final Future<bool> Function(String productId) _introEligible;

  bool get _ios => defaultTargetPlatform == TargetPlatform.iOS;

  @override
  bool get supported => true;

  @override
  late final Stream<List<StorePurchase>> updates = _iap.purchaseStream.map((list) => [for (final p in list) _convert(p)]).asBroadcastStream();

  StorePurchase _convert(PurchaseDetails p) {
    final status = switch (p.status) {
      PurchaseStatus.pending => StoreStatus.pending,
      PurchaseStatus.purchased => StoreStatus.purchased,
      PurchaseStatus.restored => StoreStatus.restored,
      PurchaseStatus.canceled => StoreStatus.canceled,
      PurchaseStatus.error => StoreStatus.error,
    };
    PurchaseProof? proof;
    final data = p.verificationData.serverVerificationData;
    if ((status == StoreStatus.purchased || status == StoreStatus.restored) && data.isNotEmpty) {
      // StoreKit 2: the transaction's JWS. Play: the purchase token.
      proof = _ios ? ApplePurchaseProof(data) : GooglePurchaseProof(productId: p.productID, purchaseToken: data);
    }
    return StorePurchase(status: status, productId: p.productID, proof: proof, error: p.error?.message, needsFinish: p.pendingCompletePurchase, native: p);
  }

  @override
  Future<bool> available() => _iap.isAvailable();

  @override
  Future<List<StorePlan>> plans() async {
    final r = await _iap.queryProductDetails(PremiumProducts.all);
    if (r.error != null && r.productDetails.isEmpty) throw StateError(r.error!.message);
    final out = <StorePlan>[];
    for (final id in [PremiumProducts.twelveMonths, PremiumProducts.sixMonths]) {
      final offers = r.productDetails.where((d) => d.id == id).toList();
      if (offers.isEmpty) continue;
      out.add(_ios ? await _applePlan(offers.first) : _playPlan(offers));
    }
    return out;
  }

  Future<StorePlan> _applePlan(ProductDetails d) async {
    var trial = true;
    if (d is AppStoreProduct2Details) {
      try {
        trial = await _introEligible(d.id);
      } catch (_) {}
    }
    return StorePlan(
      productId: d.id,
      months: PremiumProducts.monthsOf(d.id),
      price: d.price,
      rawPrice: d.rawPrice,
      currencyCode: d.currencyCode,
      freeTrial: trial,
      details: d,
    );
  }

  /// Play lists a product once per offer: the free-trial offer when the learner can
  /// still get it (Play only returns offers they are eligible for), else the base plan.
  StorePlan _playPlan(List<ProductDetails> offers) {
    ProductDetails pick = offers.first;
    var trial = false;
    String? token;
    var price = pick.price;
    var raw = pick.rawPrice;
    for (final o in offers) {
      if (o is! GooglePlayProductDetails || o.subscriptionIndex == null) continue;
      final offer = o.productDetails.subscriptionOfferDetails![o.subscriptionIndex!];
      final phases = offer.pricingPhases;
      final hasTrial = phases.any((ph) => ph.priceAmountMicros == 0);
      if (token == null || (hasTrial && !trial)) {
        pick = o;
        trial = hasTrial;
        token = offer.offerIdToken;
        price = phases.last.formattedPrice; // the renewing price, not the free phase
        raw = phases.last.priceAmountMicros / 1e6;
      }
    }
    return StorePlan(
      productId: pick.id,
      months: PremiumProducts.monthsOf(pick.id),
      price: price,
      rawPrice: raw,
      currencyCode: pick.currencyCode,
      freeTrial: trial,
      details: pick,
      offerToken: token,
    );
  }

  @override
  Future<void> buy(StorePlan plan, {String? accountId}) async {
    final d = plan.details;
    if (d == null) throw StateError('plan not loaded from the store');
    final param = d is GooglePlayProductDetails
        ? GooglePlayPurchaseParam(productDetails: d, applicationUserName: accountId, offerToken: plan.offerToken)
        : PurchaseParam(productDetails: d, applicationUserName: accountId);
    await _iap.buyNonConsumable(purchaseParam: param);
  }

  @override
  Future<void> restore() => _iap.restorePurchases();

  @override
  Future<List<StorePurchase>> pendingPurchases() async {
    if (_ios) return const [];
    final r = await _iap.getPlatformAddition<InAppPurchaseAndroidPlatformAddition>().queryPastPurchases();
    return [
      for (final p in r.pastPurchases)
        if (p.status == PurchaseStatus.purchased && p.pendingCompletePurchase) _convert(p),
    ];
  }

  @override
  Future<void> finish(StorePurchase purchase) async {
    final p = purchase.native;
    if (p is PurchaseDetails && p.pendingCompletePurchase) await _iap.completePurchase(p);
  }
}
