// Premium, In-App Purchase, Free limits and devices (wave 3).

import 'models.dart';

int _i(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;
String _s(Object? v) => v is String ? v : '';
DateTime? _t(Object? v) => v is String ? DateTime.tryParse(v)?.toLocal() : null;

/// Whether Premium applies on this device (the account can have Premium that another
/// device holds: at most 3 devices use one account's Premium).
enum DeviceAccess {
  /// This device uses the account's Premium.
  ok,

  /// The account's Premium is already on 3 other devices (DeviceLimit screen).
  limit,

  /// This device was signed out of Premium from another device.
  removed,

  /// The app sent no device id (never happens in this app).
  none,

  /// The account has no Premium.
  free;

  static DeviceAccess parse(Object? v) => DeviceAccess.values.firstWhere((d) => d.name == v, orElse: () => DeviceAccess.free);
}

/// The store subscription behind the account's Premium.
class SubscriptionInfo {
  const SubscriptionInfo({
    required this.platform,
    required this.productId,
    required this.status,
    this.expiresAt,
    this.autoRenew = false,
    this.isTrial = false,
    this.sandbox = false,
  });
  final String platform; // apple | google
  final String productId;
  final String status; // active | grace | ...
  final DateTime? expiresAt;
  final bool autoRenew, isTrial;

  /// A store test purchase (App Store sandbox / TestFlight, Play license tester): App
  /// Review and testers, not a paid plan.
  final bool sandbox;

  factory SubscriptionInfo.fromJson(Map<String, dynamic> j) => SubscriptionInfo(
    platform: _s(j['platform']),
    productId: _s(j['product_id']),
    status: _s(j['status']),
    expiresAt: _t(j['expires_at']),
    autoRenew: j['auto_renew'] == true,
    isTrial: j['is_trial'] == true,
    sandbox: j['sandbox'] == true,
  );

  Map<String, dynamic> toJson() => {
    'platform': platform,
    'product_id': productId,
    'status': status,
    'expires_at': expiresAt?.toUtc().toIso8601String(),
    'auto_renew': autoRenew,
    'is_trial': isTrial,
    if (sandbox) 'sandbox': true,
  };

  /// "12-month plan", "6-month plan".
  String get planName => productId.endsWith('6m') ? '6-month plan' : (productId.endsWith('12m') ? '12-month plan' : 'Premium plan');

  String get storeName => platform == 'apple' ? 'the App Store' : (platform == 'google' ? 'Google Play' : 'the store');
}

/// What the learner's plan allows on this device. The server decides (GET
/// /v1/me/entitlement); the app keeps the last answer for offline starts.
class Entitlement {
  const Entitlement({
    required this.isPremium,
    this.premiumUntil,
    this.accountPremium,
    this.device = DeviceAccess.free,
    this.subscription,
    this.bonusTranslations = 0,
  });

  /// Premium applies here.
  final bool isPremium;
  final DateTime? premiumUntil;

  /// The account has Premium (maybe on other devices only). Defaults to [isPremium].
  final bool? accountPremium;
  final DeviceAccess device;
  final SubscriptionInfo? subscription;

  /// Extra translations on top of the Free daily ones (referral rewards).
  final int bonusTranslations;

  bool get hasAccountPremium => accountPremium ?? isPremium;

  static const free = Entitlement(isPremium: false);

  /// Days of Premium left (rounded up), or null without an end date.
  int? daysLeft(DateTime now) {
    final u = premiumUntil;
    if (u == null || !u.isAfter(now)) return null;
    return (u.difference(now).inMinutes / (24 * 60)).ceil();
  }

  /// Premium ends soon and will not renew by itself: Profile shows "Premium ends in N days".
  bool endingSoon(DateTime now) {
    final d = daysLeft(now);
    return isPremium && d != null && d <= 14 && !(subscription?.autoRenew ?? false);
  }

  factory Entitlement.fromJson(Map<String, dynamic> j) {
    final sub = j['subscription'];
    return Entitlement(
      isPremium: j['premium'] == true,
      accountPremium: j['account_premium'] == true,
      premiumUntil: _t(j['premium_until']),
      device: DeviceAccess.parse(j['device']),
      subscription: sub is Map ? SubscriptionInfo.fromJson(sub.cast<String, dynamic>()) : null,
      bonusTranslations: _i(j['bonus_translations']),
    );
  }

  Map<String, dynamic> toJson() => {
    'premium': isPremium,
    'account_premium': hasAccountPremium,
    'premium_until': premiumUntil?.toUtc().toIso8601String(),
    'device': device.name,
    'subscription': subscription?.toJson(),
    'bonus_translations': bonusTranslations,
  };
}

/// A purchase the store reported, as the server needs it to verify.
sealed class PurchaseProof {
  const PurchaseProof();
}

/// StoreKit 2: the transaction's signed JWS (jwsRepresentation).
class ApplePurchaseProof extends PurchaseProof {
  const ApplePurchaseProof(this.signedTransaction);
  final String signedTransaction;
}

/// Google Play: the purchase token of a subscription.
class GooglePurchaseProof extends PurchaseProof {
  const GooglePurchaseProof({required this.productId, required this.purchaseToken});
  final String productId, purchaseToken;
}

/// Why the server refused a purchase.
enum PurchaseRejection {
  /// It belongs to another signed-in account.
  ownedElsewhere,

  /// The store could not confirm it.
  invalid,

  /// The server has no store credentials yet.
  unavailable,
}

class PurchaseRejectedException implements Exception {
  const PurchaseRejectedException(this.reason);
  final PurchaseRejection reason;

  String get message => switch (reason) {
    PurchaseRejection.ownedElsewhere => 'This purchase belongs to another Solo Tube account. Sign in with that account to use it.',
    PurchaseRejection.invalid => 'The store could not confirm this purchase. If you were charged, contact us from Settings.',
    PurchaseRejection.unavailable => 'Purchases can’t be confirmed right now. Your purchase is safe; we’ll try again later.',
  };
}

// ---------------------------------------------------------------- devices

/// One of the account's Premium devices.
class PremiumDevice {
  const PremiumDevice({required this.id, required this.platform, required this.name, required this.lastSeen, this.thisDevice = false});
  final String id, platform, name;
  final DateTime lastSeen;
  final bool thisDevice;

  factory PremiumDevice.fromJson(Map<String, dynamic> j) => PremiumDevice(
    id: _s(j['id']),
    platform: _s(j['platform']),
    name: _s(j['name']),
    lastSeen: _t(j['last_seen_at']) ?? DateTime.fromMillisecondsSinceEpoch(0),
    thisDevice: j['this_device'] == true,
  );

  /// "iPhone", "Android phone", "Web browser" when the device sent no name.
  String get displayName {
    if (name.isNotEmpty) return name;
    return switch (platform) {
      'ios' => 'iPhone or iPad',
      'android' => 'Android device',
      'web' => 'Web browser',
      _ => 'Unknown device',
    };
  }

  /// "Solo Tube app", "Web".
  String get kind => platform == 'web' ? 'Web' : (platform.isEmpty ? 'Device' : 'Solo Tube app');

  bool get isWeb => platform == 'web';
}

class DeviceList {
  const DeviceList({required this.devices, required this.max, required this.removalsLeft, required this.thisDevice});
  final List<PremiumDevice> devices;
  final int max, removalsLeft;
  final DeviceAccess thisDevice;

  factory DeviceList.fromJson(Map<String, dynamic> j) => DeviceList(
    devices: [for (final d in (j['devices'] as List? ?? const [])) PremiumDevice.fromJson((d as Map).cast<String, dynamic>())],
    max: j['max'] == null ? 3 : _i(j['max']),
    removalsLeft: _i(j['removals_left']),
    thisDevice: DeviceAccess.parse(j['device']),
  );

  static const empty = DeviceList(devices: [], max: 3, removalsLeft: 3, thisDevice: DeviceAccess.free);
}

/// Every Premium slot is taken (claiming one answered 409 device_limit).
class DeviceLimitException implements Exception {
  const DeviceLimitException(this.devices);
  final DeviceList devices;
}

/// The account removed 3 devices in the last 30 days.
class DeviceRemovalLimitException implements Exception {
  const DeviceRemovalLimitException();
}

// ---------------------------------------------------------------- translations

/// Today's Free tap-translations.
class TranslationQuota {
  const TranslationQuota({required this.used, required this.limit, this.bonus = 0, this.premium = false, this.day = ''});
  final int used, limit, bonus;
  final bool premium;
  final String day;

  bool get reached => !premium && used >= limit && bonus <= 0;

  factory TranslationQuota.fromJson(Map<String, dynamic> j) =>
      TranslationQuota(used: _i(j['used']), limit: _i(j['limit']), bonus: _i(j['bonus']), premium: j['premium'] == true, day: _s(j['day']));
}

/// A tap-translation: the dictionary entry and the quota after it (null: unlimited
/// or unknown).
class TranslateResult {
  const TranslateResult(this.entry, [this.quota]);
  final DictEntry entry;
  final TranslationQuota? quota;
}

/// Today's Free translations (and the bonus) are used up.
class TranslateLimitException implements Exception {
  const TranslateLimitException(this.quota);
  final TranslationQuota quota;
}

// ---------------------------------------------------------------- detailed stats

class StatsDay {
  const StatsDay({required this.day, this.watchSec = 0, this.reviews = 0, this.correct = 0, this.saved = 0});
  final DateTime day;
  final int watchSec, reviews, correct, saved;

  factory StatsDay.fromJson(Map<String, dynamic> j) => StatsDay(
    day: DateTime.tryParse(_s(j['day'])) ?? DateTime(1970),
    watchSec: _i(j['watch_sec']),
    reviews: _i(j['reviews']),
    correct: _i(j['correct']),
    saved: _i(j['saved']),
  );
}

/// Premium detailed stats for the last N days.
class LearningStats {
  const LearningStats({
    required this.days,
    required this.wordsSaved,
    required this.wordsLearned,
    required this.reviews,
    required this.correct,
    required this.watchSec,
    this.accuracyKnown = true,
  });
  final List<StatsDay> days;
  final int wordsSaved, wordsLearned, reviews, correct, watchSec;

  /// False when only review counts are known (the device's own totals).
  final bool accuracyKnown;

  /// Share of reviews not answered "Again", or null without reviews.
  double? get accuracy => reviews == 0 || !accuracyKnown ? null : correct / reviews;

  factory LearningStats.fromJson(Map<String, dynamic> j) => LearningStats(
    days: [for (final d in (j['days'] as List? ?? const [])) StatsDay.fromJson((d as Map).cast<String, dynamic>())],
    wordsSaved: _i(j['words_saved']),
    wordsLearned: _i(j['words_learned']),
    reviews: _i(j['reviews']),
    correct: _i(j['correct']),
    watchSec: _i(j['watch_sec']),
  );
}

/// Detailed stats are Premium-only (the server answered 403).
class PremiumRequiredException implements Exception {
  const PremiumRequiredException();
}
