import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_android/billing_client_wrappers.dart';
import 'package:in_app_purchase_android/in_app_purchase_android.dart';
import 'package:in_app_purchase_storekit/in_app_purchase_storekit.dart';
import 'package:in_app_purchase_storekit/store_kit_2_wrappers.dart';
import 'package:mocktail/mocktail.dart';
import 'package:solo_tube/features/premium/billing.dart';
import 'package:solo_tube/models/premium.dart';

class _MockIap extends Mock implements InAppPurchase {}

class _MockAndroid extends Mock implements InAppPurchaseAndroidPlatformAddition {}

PricingPhaseWrapper _phase(int micros, String formatted) => PricingPhaseWrapper(
  billingCycleCount: 1,
  billingPeriod: 'P6M',
  formattedPrice: formatted,
  priceAmountMicros: micros,
  priceCurrencyCode: 'VND',
  recurrenceMode: RecurrenceMode.infiniteRecurring,
);

/// A Play subscription listed once per offer, as Play does.
List<GooglePlayProductDetails> _playProduct(String id, List<(String token, List<PricingPhaseWrapper>)> offers) =>
    GooglePlayProductDetails.fromProductDetails(
      ProductDetailsWrapper(
        description: '',
        name: id,
        productId: id,
        productType: ProductType.subs,
        title: id,
        subscriptionOfferDetails: [
          for (final (token, phases) in offers) SubscriptionOfferDetailsWrapper(basePlanId: 'base', offerTags: const [], offerIdToken: token, pricingPhases: phases),
        ],
      ),
    );

ProductDetails _plain(String id, String price) => ProductDetails(id: id, title: id, description: '', price: price, rawPrice: 9.99, currencyCode: 'USD');

PurchaseDetails _purchase(PurchaseStatus status, {String data = 'server-data', bool pending = true, String id = PremiumProducts.twelveMonths}) =>
    PurchaseDetails(
        productID: id,
        verificationData: PurchaseVerificationData(localVerificationData: '', serverVerificationData: data, source: 'test'),
        transactionDate: '0',
        status: status,
      )
      ..pendingCompletePurchase = pending
      ..error = status == PurchaseStatus.error ? IAPError(source: 'test', code: 'e', message: 'Card declined') : null;

GooglePlayPurchaseDetails _playPurchase(PurchaseStateWrapper state, {required bool acknowledged}) => GooglePlayPurchaseDetails.fromPurchase(
  PurchaseWrapper(
    orderId: 'o1',
    packageName: 'app',
    purchaseTime: 0,
    purchaseToken: 'play-token',
    signature: '',
    products: const [PremiumProducts.sixMonths],
    isAutoRenewing: true,
    originalJson: '',
    isAcknowledged: acknowledged,
    purchaseState: state,
  ),
).single;

void main() {
  setUpAll(() {
    registerFallbackValue(PurchaseParam(productDetails: _plain('x', '')));
    registerFallbackValue(_purchase(PurchaseStatus.purchased));
  });

  late _MockIap iap;
  late StreamController<List<PurchaseDetails>> stream;
  setUp(() {
    iap = _MockIap();
    stream = StreamController<List<PurchaseDetails>>();
    when(() => iap.purchaseStream).thenAnswer((_) => stream.stream);
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    stream.close();
  });

  test('product ids and plan lengths', () {
    expect(PremiumProducts.monthsOf(PremiumProducts.sixMonths), 6);
    expect(PremiumProducts.monthsOf(PremiumProducts.twelveMonths), 12);
    expect(PremiumProducts.all, {PremiumProducts.sixMonths, PremiumProducts.twelveMonths});
    expect(StorePlan.listPrices.map((p) => p.months), [12, 6], reason: 'most expensive first');
  });

  test('NoBilling: unsupported, list prices, nothing pending, buying fails', () async {
    const b = NoBilling();
    expect(b.supported, isFalse);
    expect(await b.available(), isFalse);
    expect(await b.plans(), StorePlan.listPrices);
    expect(await b.pendingPurchases(), isEmpty);
    expect(await b.updates.isEmpty, isTrue);
    await b.restore();
    await b.finish(const StorePurchase(status: StoreStatus.purchased, productId: 'x'));
    await expectLater(b.buy(StorePlan.listPrices.first), throwsUnsupportedError);
  });

  group('purchase updates', () {
    test('Android: statuses map over; a paid purchase carries a Play token proof', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final b = InAppBilling(iap);
      expect(b.supported, isTrue);
      final next = b.updates.first;
      stream.add([
        _purchase(PurchaseStatus.purchased),
        _purchase(PurchaseStatus.restored, pending: false),
        _purchase(PurchaseStatus.pending),
        _purchase(PurchaseStatus.canceled),
        _purchase(PurchaseStatus.error),
        _purchase(PurchaseStatus.purchased, data: ''), // nothing to verify
      ]);
      final list = await next;
      expect(list.map((p) => p.status), [StoreStatus.purchased, StoreStatus.restored, StoreStatus.pending, StoreStatus.canceled, StoreStatus.error, StoreStatus.purchased]);
      final proof = list.first.proof as GooglePurchaseProof;
      expect(proof.productId, PremiumProducts.twelveMonths);
      expect(proof.purchaseToken, 'server-data');
      expect(list.first.needsFinish, isTrue);
      expect(list[1].needsFinish, isFalse);
      expect(list[1].proof, isA<GooglePurchaseProof>());
      expect(list[2].proof, isNull, reason: 'pending: nothing to verify yet');
      expect(list[4].error, 'Card declined');
      expect(list[5].proof, isNull);
    });

    test('iOS: the proof is the StoreKit 2 JWS', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final b = InAppBilling(iap);
      final next = b.updates.first;
      stream.add([_purchase(PurchaseStatus.purchased, data: 'jws')]);
      final p = (await next).single;
      expect((p.proof as ApplePurchaseProof).signedTransaction, 'jws');
    });
  });

  group('plans', () {
    test('Play: the free-trial offer wins and shows the renewing price', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final twelve = _playProduct(PremiumProducts.twelveMonths, [
        ('base-token', [_phase(599000000000, '599.000 ₫')]),
        (
          'trial-token',
          [_phase(0, 'Free'), _phase(599000000000, '599.000 ₫')],
        ),
      ]);
      final six = _playProduct(PremiumProducts.sixMonths, [
        ('six-base', [_phase(399000000000, '399.000 ₫')]),
      ]);
      when(() => iap.queryProductDetails(any())).thenAnswer((_) async => ProductDetailsResponse(productDetails: [...six, ...twelve], notFoundIDs: const []));
      final plans = await InAppBilling(iap).plans();
      expect(plans.map((p) => p.productId), [PremiumProducts.twelveMonths, PremiumProducts.sixMonths]);
      expect(plans[0].offerToken, 'trial-token');
      expect(plans[0].freeTrial, isTrue);
      expect(plans[0].price, '599.000 ₫');
      expect(plans[0].rawPrice, 599000);
      expect(plans[0].months, 12);
      expect(plans[1].offerToken, 'six-base');
      expect(plans[1].freeTrial, isFalse, reason: 'no trial offer: the learner already had it');
    });

    test('a product the store does not know is left out', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final six = _playProduct(PremiumProducts.sixMonths, [
        ('six-base', [_phase(1000000, '1 ₫')]),
      ]);
      when(() => iap.queryProductDetails(any())).thenAnswer(
        (_) async => ProductDetailsResponse(productDetails: six, notFoundIDs: const [PremiumProducts.twelveMonths]),
      );
      final plans = await InAppBilling(iap).plans();
      expect(plans.single.productId, PremiumProducts.sixMonths);
    });

    test('a store error with no products throws; with products it is ignored', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final err = IAPError(source: 'test', code: 'x', message: 'Store down');
      when(() => iap.queryProductDetails(any())).thenAnswer((_) async => ProductDetailsResponse(productDetails: const [], notFoundIDs: const [], error: err));
      await expectLater(InAppBilling(iap).plans(), throwsA(isA<StateError>().having((e) => e.message, 'message', 'Store down')));

      when(() => iap.queryProductDetails(any())).thenAnswer(
        (_) async => ProductDetailsResponse(productDetails: [_plain(PremiumProducts.twelveMonths, r'$9.99')], notFoundIDs: const [], error: err),
      );
      final plans = await InAppBilling(iap).plans();
      expect(plans.single.price, r'$9.99');
      expect(plans.single.freeTrial, isTrue, reason: 'not a StoreKit 2 product: trial assumed');
      expect(plans.single.currencyCode, 'USD');
    });
  });

  group('App Store plans', () {
    AppStoreProduct2Details sk2(String id, String price) => AppStoreProduct2Details.fromSK2Product(
      SK2Product(
        id: id,
        displayName: 'Premium',
        displayPrice: price,
        description: '',
        price: 9.99,
        type: SK2ProductType.autoRenewable,
        priceLocale: SK2PriceLocale(currencyCode: 'USD', currencySymbol: r'$'),
      ),
    );

    test('StoreKit 2 says per product whether the free trial is still there; a failed check assumes it is', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      when(() => iap.queryProductDetails(any())).thenAnswer(
        (_) async => ProductDetailsResponse(
          productDetails: [sk2(PremiumProducts.sixMonths, r'$5.99'), sk2(PremiumProducts.twelveMonths, r'$9.99')],
          notFoundIDs: const [],
        ),
      );
      final asked = <String>[];
      final plans = await InAppBilling(iap, (id) async {
        asked.add(id);
        if (id == PremiumProducts.sixMonths) throw StateError('StoreKit unavailable');
        return false;
      }).plans();
      expect(asked, [PremiumProducts.twelveMonths, PremiumProducts.sixMonths]);
      expect(plans.map((p) => (p.productId, p.price, p.months, p.freeTrial)), [
        (PremiumProducts.twelveMonths, r'$9.99', 12, false),
        (PremiumProducts.sixMonths, r'$5.99', 6, true),
      ]);
      expect(plans.first.details, isA<AppStoreProduct2Details>());
    });
  });

  group('buy, restore, finish', () {
    test('a plan without store details cannot be bought', () async {
      await expectLater(InAppBilling(iap).buy(StorePlan.listPrices.first), throwsStateError);
    });

    test('Play purchases carry the offer token and the account id', () async {
      final d = _playProduct(PremiumProducts.sixMonths, [
        ('tok', [_phase(1, '1')]),
      ]).single;
      when(() => iap.buyNonConsumable(purchaseParam: any(named: 'purchaseParam'))).thenAnswer((_) async => true);
      await InAppBilling(iap).buy(
        StorePlan(productId: d.id, months: 6, price: '', rawPrice: 0, currencyCode: '', details: d, offerToken: 'tok'),
        accountId: 'user-1',
      );
      final param = verify(() => iap.buyNonConsumable(purchaseParam: captureAny(named: 'purchaseParam'))).captured.single as GooglePlayPurchaseParam;
      expect(param.offerToken, 'tok');
      expect(param.applicationUserName, 'user-1');
    });

    test('App Store purchases use a plain purchase param', () async {
      when(() => iap.buyNonConsumable(purchaseParam: any(named: 'purchaseParam'))).thenAnswer((_) async => true);
      final d = _plain(PremiumProducts.twelveMonths, r'$1');
      await InAppBilling(iap).buy(StorePlan(productId: d.id, months: 12, price: '', rawPrice: 0, currencyCode: '', details: d), accountId: 'u');
      final param = verify(() => iap.buyNonConsumable(purchaseParam: captureAny(named: 'purchaseParam'))).captured.single as PurchaseParam;
      expect(param, isNot(isA<GooglePlayPurchaseParam>()));
      expect(param.applicationUserName, 'u');
    });

    test('availability and restore go to the store', () async {
      when(() => iap.isAvailable()).thenAnswer((_) async => true);
      when(() => iap.restorePurchases()).thenAnswer((_) async {});
      final b = InAppBilling(iap);
      expect(await b.available(), isTrue);
      await b.restore();
      verify(() => iap.restorePurchases()).called(1);
    });

    test('finish completes only a store transaction still waiting', () async {
      when(() => iap.completePurchase(any())).thenAnswer((_) async {});
      final b = InAppBilling(iap);
      final waiting = _purchase(PurchaseStatus.purchased);
      await b.finish(StorePurchase(status: StoreStatus.purchased, productId: 'x', native: waiting));
      await b.finish(StorePurchase(status: StoreStatus.purchased, productId: 'x', native: _purchase(PurchaseStatus.purchased, pending: false)));
      await b.finish(const StorePurchase(status: StoreStatus.purchased, productId: 'x', native: 'not a purchase'));
      verify(() => iap.completePurchase(waiting)).called(1);
      verifyNoMoreInteractions(iap);
    });
  });

  group('pending purchases', () {
    test('iOS answers none (StoreKit redelivers on its own)', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      expect(await InAppBilling(iap).pendingPurchases(), isEmpty);
    });

    test('Play: paid, unacknowledged purchases only', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final android = _MockAndroid();
      when(() => iap.getPlatformAddition<InAppPurchaseAndroidPlatformAddition>()).thenReturn(android);
      when(() => android.queryPastPurchases()).thenAnswer(
        (_) async => QueryPurchaseDetailsResponse(
          pastPurchases: [
            _playPurchase(PurchaseStateWrapper.purchased, acknowledged: false),
            _playPurchase(PurchaseStateWrapper.purchased, acknowledged: true),
            _playPurchase(PurchaseStateWrapper.pending, acknowledged: false),
          ],
        ),
      );
      final pending = await InAppBilling(iap).pendingPurchases();
      expect(pending, hasLength(1));
      expect(pending.single.status, StoreStatus.purchased);
      expect(pending.single.needsFinish, isTrue);
      expect((pending.single.proof as GooglePurchaseProof).purchaseToken, 'play-token');
    });
  });
}
