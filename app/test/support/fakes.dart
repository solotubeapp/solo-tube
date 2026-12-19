import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/core/streak.dart';
import 'package:solo_tube/core/words.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/data/repository.dart';
import 'package:solo_tube/models/fsrs.dart';
import 'package:solo_tube/models/learning.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/models/premium.dart';

class FakeAuth implements AuthService {
  FakeAuth({this.state = const AuthState(AuthKind.guest, uid: 'guest-1')});
  AuthState state;
  final _ctrl = StreamController<AuthState>.broadcast();

  void switchTo(AuthState s) {
    state = s;
    _ctrl.add(s);
  }

  @override
  Stream<AuthState> get changes => _ctrl.stream;
  @override
  AuthState get current => state;
  @override
  Future<void> ensureGuest() async {}
  @override
  Future<String?> idToken({bool forceRefresh = false}) async => 'dev:${state.uid}';
  /// Sign-in methods offered (none by default, like a build without Firebase).
  bool offersApple = false, offersGoogle = false, offersEmail = false;
  @override
  bool get supportsApple => offersApple;
  @override
  bool get supportsGoogle => offersGoogle;
  @override
  bool get supportsEmail => offersEmail;

  /// Google sign-in: signs in to this account (null: the learner cancels).
  AuthState? googleAccount;
  @override
  Future<void> signInWithGoogle() async {
    final a = googleAccount;
    if (a != null) switchTo(a);
  }
  @override
  Future<void> signInWithApple() async {}

  /// Sign in with Apple behind the account, and the codes a fresh Apple confirmation
  /// gives in turn (null: the learner cancels; an [AuthException]: it fails).
  bool apple = false;
  final appleCodes = <Object?>[];
  int appleConfirms = 0;
  @override
  bool get usesApple => apple;
  @override
  Future<String?> appleAuthorizationCode() async {
    appleConfirms++;
    final next = appleCodes.isEmpty ? null : appleCodes.removeAt(0);
    if (next is Exception) throw next;
    return next as String?;
  }
  @override
  Future<void> startEmail(String email) async {}
  @override
  Future<void> verifyEmail(String email, String code) async {}
  int signOuts = 0;
  @override
  Future<void> signOut() async => signOuts++;
}

DioException offlineError() => DioException(
  requestOptions: RequestOptions(path: '/'),
  type: DioExceptionType.connectionError,
);

DioException httpError(int code) => DioException(
  requestOptions: RequestOptions(path: '/'),
  response: Response(
    requestOptions: RequestOptions(path: '/'),
    statusCode: code,
  ),
);

/// In-memory server for the learner-state calls; everything else is unused.
class FakeRepo extends Fake implements SoloRepository {
  FakeRepo({this.syncs = true});
  final bool syncs;
  bool offline = false;
  int? limit = 50;

  /// Server-side words by lemma (null = tombstone) and the change log.
  final server = <String, SavedWord?>{};
  final revs = <String, int>{};
  int rev = 0;
  final calls = <String>[];
  final reviews = <Map<String, Object?>>[];
  final activity = <String, ActivityTotals>{};
  Set<String> putRejections = {};

  /// Words uploaded with the legacy (wave 1) flag.
  final legacyPuts = <String>{};

  /// Called at the start of every wordsSince; a test can make the pull wait on it.
  Future<void> Function()? beforePull;

  void _check() {
    if (offline) throw offlineError();
  }

  /// DELETE /v1/me: how often it was called, the Apple codes sent, and the error it
  /// fails with (if any). [deleteAccountErrors] are used first, one per call.
  int deleteAccountCalls = 0;
  final deleteAccountCodes = <String?>[];
  Object? deleteAccountError;
  final deleteAccountErrors = <Object?>[];

  @override
  Future<void> deleteAccount({String? appleAuthorizationCode}) async {
    deleteAccountCalls++;
    deleteAccountCodes.add(appleAuthorizationCode);
    final e = deleteAccountErrors.isNotEmpty ? deleteAccountErrors.removeAt(0) : deleteAccountError;
    if (e != null) throw e;
  }

  void serverPut(SavedWord w) {
    server[w.key] = w;
    revs[w.key] = ++rev;
  }

  void serverDelete(String key) {
    server[key] = null;
    revs[key] = ++rev;
  }

  @override
  bool get syncsLearnerState => syncs;

  @override
  Future<WordsDelta> wordsSince(String cursor) async {
    await beforePull?.call();
    _check();
    calls.add('get $cursor');
    final since = int.parse(cursor);
    final items = [
      for (final e in revs.entries)
        if (e.value > since) RemoteWord(lemma: e.key, deleted: server[e.key] == null, rev: e.value, word: server[e.key] ?? word(e.key)),
    ]..sort((a, b) => a.rev.compareTo(b.rev));
    return WordsDelta(
      items: items,
      cursor: '${items.isEmpty ? since : items.last.rev}',
      hasMore: false,
      limit: limit,
      count: server.values.where((w) => w != null).length,
    );
  }

  @override
  Future<void> putWord(SavedWord w, String lang, {bool legacy = false}) async {
    _check();
    calls.add('put ${w.key}');
    if (putRejections.contains(w.key)) throw const WordLimitException();
    if (legacy) legacyPuts.add(w.key);
    final old = server[w.key];
    serverPut(old == null ? w : w.withCard(old.flashcard));
  }

  @override
  Future<void> deleteWord(String lemma) async {
    _check();
    calls.add('delete $lemma');
    serverDelete(lemma);
  }

  @override
  Future<void> postReviews(List<Map<String, Object?>> r) async {
    _check();
    calls.add('reviews ${r.length}');
    reviews.addAll(r);
    for (final x in r) {
      final w = server[x['lemma']];
      if (w != null) serverPut(w.withCard(FsrsCard.fromJson((x['card'] as Map).cast<String, dynamic>())));
    }
  }

  @override
  Future<StreakSnapshot> postActivity(int tz, Map<String, ActivityTotals> days) async {
    _check();
    calls.add('activity ${days.keys.join(',')}');
    activity.addAll(days);
    final active = [
      for (final e in activity.entries)
        if (e.value.active) e.key,
    ]..sort();
    return StreakSnapshot(current: 0, best: 0, days: active);
  }

  @override
  Future<void> updateSettings(Map<String, Object?> patch) async {
    calls.add('settings $patch');
  }

  // ------------------------------------------------------------ Premium (wave 3)

  /// What GET /v1/me/entitlement answers.
  Entitlement entitlementAnswer = Entitlement.free;
  DeviceList deviceList = DeviceList.empty;
  LearningStats? statsAnswer;
  Object? statsError;
  final removed = <(String, bool)>[];
  bool removalLimit = false;

  @override
  Future<Entitlement> entitlement() async {
    _check();
    calls.add('entitlement');
    return entitlementAnswer;
  }

  @override
  Future<DeviceList> devices() async {
    _check();
    return deviceList;
  }

  @override
  Future<DeviceList> removeDevice(String deviceId, {bool claim = false}) async {
    _check();
    if (removalLimit) throw const DeviceRemovalLimitException();
    removed.add((deviceId, claim));
    final left = [
      for (final d in deviceList.devices)
        if (d.id != deviceId) d,
    ];
    deviceList = DeviceList(
      devices: [
        ...left,
        if (claim) PremiumDevice(id: 'this', platform: 'web', name: 'Chrome on Mac', lastSeen: DateTime.now(), thisDevice: true),
      ],
      max: deviceList.max,
      removalsLeft: deviceList.removalsLeft - 1,
      thisDevice: claim ? DeviceAccess.ok : deviceList.thisDevice,
    );
    if (claim) {
      entitlementAnswer = Entitlement(
        isPremium: true,
        accountPremium: true,
        premiumUntil: entitlementAnswer.premiumUntil,
        device: DeviceAccess.ok,
        subscription: entitlementAnswer.subscription,
      );
    }
    return deviceList;
  }

  @override
  Future<Entitlement> claimDevice() async {
    _check();
    calls.add('claim');
    if (deviceList.devices.where((d) => !d.thisDevice).length >= deviceList.max) throw DeviceLimitException(deviceList);
    entitlementAnswer = Entitlement(isPremium: true, accountPremium: true, premiumUntil: entitlementAnswer.premiumUntil, device: DeviceAccess.ok);
    return entitlementAnswer;
  }

  @override
  Future<LearningStats> stats(int days, int tzOffsetMinutes) async {
    _check();
    calls.add('stats $days $tzOffsetMinutes');
    if (statsError != null) throw statsError!;
    return statsAnswer ?? const LearningStats(days: [], wordsSaved: 0, wordsLearned: 0, reviews: 0, correct: 0, watchSec: 0);
  }

  /// Tap-translations go to [lookup] (tests override it).
  @override
  Future<TranslateResult> translate(String word, String lang) async => TranslateResult(await lookup(word, lang));
}

SavedWord word(
  String lemma, {
  String meaning = 'nghĩa',
  String pos = 'noun',
  FsrsCard? card,
  DateTime? savedAt,
  String sentence = '',
  String videoId = 'vid00000001',
}) => SavedWord(
  word: lemma,
  entry: DictEntry(lemma: lemma, ipaUs: '/$lemma/', ipaUk: '', pos: pos, meaning: meaning, definition: '', tip: ''),
  sentence: sentence.isEmpty ? 'I like to $lemma every day.' : sentence,
  videoId: videoId,
  at: 12,
  savedAt: savedAt ?? DateTime.utc(2026, 12, 1),
  card: card,
);

/// A card in long-term review, due [inDays] from [now] with the given stability.
FsrsCard reviewCard(DateTime now, {required double inDays, double stability = 5}) => FsrsCard(
  state: CardState.review,
  step: null,
  stability: stability,
  difficulty: 5,
  due: now.toUtc().add(Duration(minutes: (inDays * 24 * 60).round())),
  lastReview: now.toUtc().subtract(const Duration(days: 1)),
  reps: 3,
);

class Env {
  Env(this.container, this.repo, this.auth, this.local);
  final ProviderContainer container;
  final FakeRepo repo;
  final FakeAuth auth;
  final LocalStore local;

  T read<T>(ProviderListenable<T> p) => container.read(p);
  SavedWordsNotifier get words => container.read(savedWordsProvider.notifier);
  StreakNotifier get streak => container.read(streakProvider.notifier);
}

/// Providers for unit tests. [now] fixes the clock; the FSRS scheduler has no fuzz.
Future<Env> makeEnv({Map<String, Object> prefs = const {}, FakeRepo? repo, FakeAuth? auth, DateTime Function()? now, List<SavedWord> words = const []}) async {
  SharedPreferences.setMockInitialValues(prefs);
  final local = LocalStore(await SharedPreferences.getInstance());
  if (words.isNotEmpty) await local.setSavedWords(words);
  final r = repo ?? FakeRepo();
  final a = auth ?? FakeAuth();
  final c = ProviderContainer(
    overrides: [
      localStoreProvider.overrideWithValue(local),
      authServiceProvider.overrideWithValue(a),
      repositoryProvider.overrideWithValue(r),
      fsrsSchedulerProvider.overrideWithValue(FsrsScheduler(enableFuzzing: false)),
      if (now != null) clockProvider.overrideWithValue(now),
    ],
  );
  addTearDown(c.dispose);
  return Env(c, r, a, local);
}

/// Lets queued microtasks and fake async calls finish.
Future<void> settle() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}
