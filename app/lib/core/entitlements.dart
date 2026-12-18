import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/colors.dart';
import '../widgets/common.dart';
import '../widgets/sheets.dart';
import 'providers.dart';

/// Free plan limits (plan doc, "Free/Premium"). The server enforces the ones that
/// cost money (AI explain); the app enforces the rest and mirrors the server.
abstract final class FreeLimits {
  static const translationsPerDay = 20;
  static const savedWords = 50;
  static const dictationPerDay = 5;
  static const aiExplainLifetime = 5;
}

/// What the learner's plan allows. Wave 3 fills this from App Store / Play
/// purchases (and the server's premium_until); until then everyone is Free,
/// except that a local developer switch can turn Premium on for testing.
class Entitlement {
  const Entitlement({required this.isPremium, this.premiumUntil});
  final bool isPremium;
  final DateTime? premiumUntil;

  static const free = Entitlement(isPremium: false);
}

class EntitlementNotifier extends Notifier<Entitlement> {
  @override
  Entitlement build() {
    final dev = ref.read(localStoreProvider).settings['dev_premium'] == true;
    return dev ? const Entitlement(isPremium: true) : Entitlement.free;
  }

  /// Developer/test switch only (Settings > About, long-press version).
  Future<void> setDevPremium(bool on) async {
    await ref.read(localStoreProvider).mergeSettings({'dev_premium': on});
    state = on ? const Entitlement(isPremium: true) : Entitlement.free;
  }
}

final entitlementProvider = NotifierProvider<EntitlementNotifier, Entitlement>(EntitlementNotifier.new);

/// Opens the upgrade screen for a Premium-only feature. Wave 3 replaces the body
/// with the real Premium paywall (route /premium); every caller stays the same.
Future<void> showPremium(BuildContext context, {required String feature}) {
  return showAppSheet<void>(
    context: context,
    builder: (context) {
      final p = context.pal;
      return SheetSurface(
        key: const ValueKey('premium-sheet'),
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
                child: const Icon(Icons.workspace_premium_outlined, color: StColors.gold, size: 28),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'Solo Tube Premium',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: p.text),
            ),
            const SizedBox(height: 8),
            Text('$feature is part of Premium. Plans open in the next update.', style: TextStyle(fontSize: 15, height: 1.45, color: p.muted)),
            const SizedBox(height: 22),
            PrimaryButton(label: 'OK', height: 52, onPressed: () => Navigator.of(context).pop()),
          ],
        ),
      );
    },
  );
}
