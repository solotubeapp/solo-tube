part of 'static_repository.dart';

/// Premium in the static web preview (wave 3): there is no server and no store, so the
/// preview is always Free and purchases explain that they happen in the app. Free
/// translations are counted on the device.
mixin _StaticPremium {
  LocalStore get _local;
  DateTime Function() get _now;
  Future<DictEntry> lookup(String word, String lang, {bool audioOnly = false});

  /// The developer Premium switch (debug builds only).
  bool get _devPremium => kDebugMode && _local.settings['dev_premium'] == true;

  Future<Entitlement> entitlement() async => _devPremium ? const Entitlement(isPremium: true, device: DeviceAccess.ok) : Entitlement.free;

  Future<Entitlement> verifyPurchase(PurchaseProof proof) async => throw const PurchaseRejectedException(PurchaseRejection.unavailable);

  Future<DeviceList> devices() async => DeviceList.empty;

  Future<Entitlement> claimDevice() async => entitlement();

  Future<DeviceList> removeDevice(String deviceId, {bool claim = false}) async => throw const NotFoundException();

  String get _today {
    final n = _now();
    return '${n.year}-${n.month.toString().padLeft(2, '0')}-${n.day.toString().padLeft(2, '0')}';
  }

  /// Words translated today on this device (a new day starts empty).
  Set<String> _translatedToday() {
    final t = _local.translations;
    return t.day == _today ? t.words.toSet() : <String>{};
  }

  TranslationQuota _quota(Set<String> words) => TranslationQuota(used: words.length, limit: FreeLimits.translationsPerDay, day: _today);

  Future<TranslateResult> translate(String word, String lang) async {
    if (_devPremium) return TranslateResult(await lookup(word, lang));
    final key = normalizeWord(word);
    // Words already translated today are free again; a new one needs a free slot.
    if (!_translatedToday().contains(key) && _translatedToday().length >= FreeLimits.translationsPerDay) {
      throw TranslateLimitException(_quota(_translatedToday()));
    }
    final entry = await lookup(word, lang); // only words that have an entry count
    final words = _translatedToday();
    if (words.add(key)) await _local.setTranslations(_today, words.toList());
    return TranslateResult(entry, _quota(words));
  }

  Future<TranslationQuota> translationQuota() async => _devPremium ? const TranslationQuota(used: 0, limit: 0, premium: true) : _quota(_translatedToday());

  /// Detailed stats from what this device knows (debug Premium only: the preview is Free).
  Future<LearningStats> stats(int days, int tzOffsetMinutes) async {
    if (!_devPremium) throw const PremiumRequiredException();
    final totals = ((_local.streak?['totals'] as Map?) ?? const {}).cast<String, dynamic>();
    final words = _local.savedWords;
    final now = _now();
    final today = DateTime(now.year, now.month, now.day);
    String key(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    final list = <StatsDay>[];
    var watch = 0, reviews = 0;
    for (var i = days - 1; i >= 0; i--) {
      final d = today.subtract(Duration(days: i));
      final t = totals[key(d)];
      final a = t is List ? ActivityTotals.fromJson(t) : const ActivityTotals();
      final saved = words.where((w) => key(w.savedAt.toLocal()) == key(d)).length;
      list.add(StatsDay(day: d, watchSec: a.watchSec, reviews: a.reviews, saved: saved));
      watch += a.watchSec;
      reviews += a.reviews;
    }
    final learned = words
        .where((w) => w.flashcard.state == CardState.review && (w.flashcard.stability ?? 0) >= 21 && w.flashcard.due.isAfter(now.toUtc()))
        .length;
    return LearningStats(days: list, wordsSaved: words.length, wordsLearned: learned, reviews: reviews, correct: 0, watchSec: watch, accuracyKnown: false);
  }
}
