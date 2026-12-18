import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../features/premium/premium_screen.dart';
import '../models/premium.dart';
import 'providers.dart';

export '../models/premium.dart' show Entitlement, DeviceAccess, SubscriptionInfo;

/// Free plan limits (plan doc, "Free/Premium"). The server enforces them where it owns
/// the data (translations, AI explain, dictation, saved words, detailed stats); the
/// app mirrors them so it can explain a limit before asking the server.
abstract final class FreeLimits {
  static const translationsPerDay = 20;
  static const savedWords = 50;
  static const dictationPerDay = 5;
  static const aiExplainLifetime = 5;
}

/// The learner's plan on this device. The server decides (GET /v1/me/entitlement):
/// it knows the store subscriptions and which 3 devices use the account's Premium.
/// The last answer is kept on the device so an offline start keeps Premium; it is
/// refreshed at launch, on sign-in changes, when the app comes back to the
/// foreground and after a purchase, restore or device change.
class EntitlementNotifier extends Notifier<Entitlement> {
  DateTime? _lastRefresh;
  Future<Entitlement>? _inFlight;

  /// Bumped by [reset] (the account changed): answers to requests made before are
  /// about the previous account and are dropped.
  int _generation = 0;

  @override
  Entitlement build() {
    if (_devPremium) return const Entitlement(isPremium: true, device: DeviceAccess.ok);
    final cached = ref.read(localStoreProvider).entitlement;
    if (cached == null) return Entitlement.free;
    final e = Entitlement.fromJson(cached);
    // A cached period that has ended is Free until the server says otherwise.
    final until = e.premiumUntil;
    if (e.isPremium && until != null && !until.isAfter(DateTime.now())) return Entitlement.free;
    return e;
  }

  /// The developer switch (Settings > About in debug builds). Release builds ignore it.
  bool get _devPremium => kDebugMode && ref.read(localStoreProvider).settings['dev_premium'] == true;

  /// Asks the server. Failures keep the current state. [minInterval] skips the call
  /// when the last refresh was that recent (app resume).
  Future<Entitlement> refresh({Duration minInterval = Duration.zero}) {
    final last = _lastRefresh;
    if (last != null && DateTime.now().difference(last) < minInterval) return Future.value(state);
    final existing = _inFlight;
    if (existing != null) return existing;
    late final Future<Entitlement> f;
    f = _refresh().whenComplete(() {
      if (identical(_inFlight, f)) _inFlight = null;
    });
    return _inFlight = f;
  }

  Future<Entitlement> _refresh() async {
    final before = state;
    final generation = _generation;
    try {
      final e = await ref.read(repositoryProvider).entitlement();
      if (!ref.mounted) return e;
      if (generation != _generation) return state; // asked for the previous account
      _lastRefresh = DateTime.now();
      await apply(e);
    } catch (_) {
      // Offline or server down: keep what we know.
    }
    return ref.mounted ? state : before;
  }

  /// Adopts an entitlement the server returned (purchase, device change).
  Future<void> apply(Entitlement e) async {
    if (!ref.mounted || _devPremium) return;
    state = e;
    await ref.read(localStoreProvider).setEntitlement(e.toJson());
  }

  /// Signing out / deleting the account: back to Free until the server says otherwise.
  Future<void> reset() async {
    _generation++;
    _inFlight = null;
    _lastRefresh = null;
    state = _devPremium ? const Entitlement(isPremium: true, device: DeviceAccess.ok) : Entitlement.free;
    await ref.read(localStoreProvider).setEntitlement(null);
  }

  /// Developer/test switch only (debug builds).
  Future<void> setDevPremium(bool on) async {
    assert(kDebugMode, 'dev Premium is a debug-build switch');
    if (!kDebugMode) return;
    await ref.read(localStoreProvider).mergeSettings({'dev_premium': on});
    state = on ? const Entitlement(isPremium: true, device: DeviceAccess.ok) : Entitlement.free;
  }
}

final entitlementProvider = NotifierProvider<EntitlementNotifier, Entitlement>(EntitlementNotifier.new);

/// Opens the Premium screen (route /premium). [feature] names what the learner tried
/// to use, so the screen can say why it opened (e.g. "AI explain").
Future<void> showPremium(BuildContext context, {required String feature}) async {
  final router = GoRouter.maybeOf(context);
  if (router != null) {
    await router.push<void>(Uri(path: '/premium', queryParameters: {'feature': feature}).toString());
    return;
  }
  await Navigator.of(context, rootNavigator: true).push<void>(MaterialPageRoute(fullscreenDialog: true, builder: (_) => PremiumScreen(feature: feature)));
}
