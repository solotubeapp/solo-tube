import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../auth/auth_service.dart';
import '../../core/entitlements.dart';
import '../../core/providers.dart';
import 'purchase_controller.dart';

/// How often coming back to the app asks the server about Premium.
const entitlementResumeInterval = Duration(seconds: 30);

/// Wires Premium at app start (main): the store's purchase stream and the purchases
/// Play still holds unacknowledged (so unfinished transactions are confirmed with the
/// server, at launch and when the app comes back), the entitlement refresh at launch, on
/// sign-in changes and when the app comes back, and the DeviceLimit screen when the
/// account's Premium is not available on this device.
class PremiumStartup {
  PremiumStartup(this._container, {required this.router});

  final ProviderContainer _container;
  final GoRouter Function() router;
  final _subs = <StreamSubscription<Object?>>[];
  ProviderSubscription<Entitlement>? _entSub;
  AppLifecycleListener? _lifecycle;
  String? _limitShownFor;

  void start(AuthService auth) {
    final purchases = _container.read(purchaseControllerProvider.notifier);
    final ent = _container.read(entitlementProvider.notifier);
    unawaited(ent.refresh());
    unawaited(purchases.syncPending());
    _subs.add(
      auth.changes.map((a) => a.uid).distinct().skip(1).listen((_) async {
        _container.read(purchaseControllerProvider.notifier).accountChanged();
        _limitShownFor = null;
        await ent.reset();
        await ent.refresh();
      }),
    );
    _lifecycle = AppLifecycleListener(
      onResume: () {
        unawaited(ent.refresh(minInterval: entitlementResumeInterval));
        unawaited(purchases.syncPending(minInterval: entitlementResumeInterval));
      },
    );
    _entSub = _container.listen<Entitlement>(entitlementProvider, (_, e) => _maybeShowLimit(e), fireImmediately: true);
  }

  void _maybeShowLimit(Entitlement e) {
    if (!e.hasAccountPremium || !(e.device == DeviceAccess.limit || e.device == DeviceAccess.removed)) return;
    final key = e.premiumUntil?.toIso8601String() ?? 'none';
    if (_container.read(localStoreProvider).deviceLimitDismissed == key || _limitShownFor == key) return;
    _limitShownFor = key;
    final r = router();
    if (r.state.matchedLocation == '/devices/limit') return;
    unawaited(r.push<void>('/devices/limit'));
  }

  void dispose() {
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _entSub?.close();
    _lifecycle?.dispose();
  }
}
