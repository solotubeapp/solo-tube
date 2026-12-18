import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/growth_repository.dart';
import '../models/growth.dart';
import 'providers.dart';

/// Overridden in main() (the API, or the static preview's long links).
final growthRepositoryProvider = Provider<GrowthRepository>((ref) => const StaticGrowthRepository());

/// The upper-cased invite code in [raw] (spaces and dashes dropped), or null when it
/// cannot be one. Mirrors the server's rule.
String? normalizeInviteCode(String raw) {
  final s = raw.trim().toUpperCase().replaceAll(RegExp(r'[\s-]'), '');
  return RegExp(r'^[A-Z0-9]{4,16}$').hasMatch(s) ? s : null;
}

/// The invite code in a pasted text: a bare code or an invite link (…/i/<code>).
String? inviteCodeFrom(String text) {
  final link = RegExp(r'/i/([A-Za-z0-9-]{4,20})').firstMatch(text);
  return normalizeInviteCode(link?.group(1) ?? text);
}

/// An invite code waiting to be claimed (opened from a link, typed by a guest, or
/// left by the web landing page).
class PendingInvite {
  const PendingInvite(this.code, this.at);
  final String code;
  final DateTime at;
}

/// The invite to claim once the learner is signed in. Kept on the device for
/// [maxAge] (claims only work in an account's first 7 days anyway).
class PendingInviteNotifier extends Notifier<PendingInvite?> {
  static const maxAge = Duration(days: 7);

  @override
  PendingInvite? build() {
    final raw = ref.read(localStoreProvider).pendingInvite;
    final code = normalizeInviteCode('${raw?['code'] ?? ''}');
    final at = raw?['at'] is num ? DateTime.fromMillisecondsSinceEpoch((raw!['at'] as num).toInt()) : null;
    if (code == null || at == null || DateTime.now().difference(at) > maxAge) {
      if (raw != null) unawaited(ref.read(localStoreProvider).setPendingInvite(null));
      return null;
    }
    return PendingInvite(code, at);
  }

  /// Remembers [raw] (a code or an invite link); false when it is not a code.
  Future<bool> set(String raw) async {
    final code = inviteCodeFrom(raw);
    if (code == null) return false;
    final now = DateTime.now();
    await ref.read(localStoreProvider).setPendingInvite({'code': code, 'at': now.millisecondsSinceEpoch});
    state = PendingInvite(code, now);
    return true;
  }

  Future<void> clear() async {
    await ref.read(localStoreProvider).setPendingInvite(null);
    state = null;
  }
}

final pendingInviteProvider = NotifierProvider<PendingInviteNotifier, PendingInvite?>(PendingInviteNotifier.new);

/// The Invite friends screen's data: null for guests and in the static preview
/// (the screen explains what to do instead).
class ReferralNotifier extends AsyncNotifier<ReferralInfo?> {
  @override
  Future<ReferralInfo?> build() async {
    final repo = ref.watch(growthRepositoryProvider);
    if (!repo.online) return null;
    final auth = ref.watch(authStateProvider).value ?? ref.read(authServiceProvider).current;
    if (!auth.signedIn) return null;
    try {
      return await repo.referral();
    } on RedeemException catch (e) {
      // The token is still a guest's (sign-in in progress): same as a guest.
      if (e.code == 'sign_in_required') return null;
      rethrow;
    }
  }

  /// Claims invite [code]. On success the pending invite is cleared and the screen's
  /// data reloaded; a refusal that retrying cannot fix clears it too. Throws
  /// [RedeemException].
  Future<RedeemResult> redeem(String code) async {
    final repo = ref.read(growthRepositoryProvider);
    final pending = ref.read(pendingInviteProvider.notifier);
    try {
      final r = await repo.redeem(code, deviceId: ref.read(localStoreProvider).deviceId);
      await pending.clear();
      state = AsyncData(await repo.referral());
      return r;
    } on RedeemException catch (e) {
      if (!const {'offline', 'rate_limited', 'sign_in_required', 'unknown_code'}.contains(e.code)) await pending.clear();
      rethrow;
    }
  }
}

final referralProvider = AsyncNotifierProvider.autoDispose<ReferralNotifier, ReferralInfo?>(ReferralNotifier.new);

/// The link printed on a share card: a short `/s/<id>` link from the server, or the
/// app's long link when there is none (static preview, offline). Never fails.
final shareUrlProvider = FutureProvider.autoDispose.family<ShareUrl, ShareTarget>((ref, target) async {
  final repo = ref.read(growthRepositoryProvider);
  try {
    return await repo.shareUrl(target).timeout(const Duration(seconds: 6));
  } catch (_) {
    return longShareUrl(target.path);
  }
});
