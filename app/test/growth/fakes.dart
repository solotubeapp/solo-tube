import 'package:solo_tube/data/growth_repository.dart';
import 'package:solo_tube/data/repository.dart';
import 'package:solo_tube/models/growth.dart';

/// A server for invites and links, scripted by the test.
class FakeGrowth implements GrowthRepository {
  FakeGrowth({ReferralInfo? info, this.online = true}) : info = info ?? referralInfo();

  @override
  final bool online;
  ReferralInfo info;

  /// The error code the next redeem answers with (null: success).
  String? redeemError;
  final redeemed = <(String code, String device)>[];
  final linkRequests = <ShareTarget>[];
  final links = <String, ResolvedLink>{};
  bool linksOffline = false;

  @override
  Future<ReferralInfo> referral() async {
    if (!online) throw const GrowthUnavailableException();
    return info;
  }

  @override
  Future<RedeemResult> redeem(String code, {required String deviceId}) async {
    redeemed.add((code, deviceId));
    final e = redeemError;
    if (e != null) throw RedeemException(e);
    final r = Redemption(code: code, inviterName: 'Linh Tran', bonus: 100);
    info = referralInfo(redeemed: r, canRedeem: false, bonus: info.bonusTranslations + 100, friends: info.friends);
    return RedeemResult(redemption: r, already: false, bonusTranslations: info.bonusTranslations);
  }

  bool resolveOffline = false;

  @override
  Future<ShareUrl> shareUrl(ShareTarget target) async {
    linkRequests.add(target);
    if (linksOffline) throw Exception('offline');
    return const ShareUrl('https://solo.test/s/Ab3dE6gH', short: true);
  }

  @override
  Future<ResolvedLink> resolve(String id) async {
    if (resolveOffline) throw Exception('offline');
    final l = links[id];
    if (l == null) throw const NotFoundException();
    return l;
  }
}

ReferralInfo referralInfo({Redemption? redeemed, bool canRedeem = true, int bonus = 0, List<InvitedFriend>? friends}) => ReferralInfo(
  code: 'MINH4K7',
  url: 'https://solo.test/i/MINH4K7',
  joined: friends?.length ?? 2,
  rewarded: friends?.length ?? 2,
  bonusEarned: (friends?.length ?? 2) * 100,
  friends:
      friends ??
      [
        InvitedFriend(name: 'Linh Tran', joinedAt: DateTime(2026, 12, 1), rewarded: true),
        InvitedFriend(name: '', joinedAt: DateTime(2026, 12, 2), rewarded: false),
      ],
  redeemed: redeemed,
  canRedeem: canRedeem,
  redeemUntil: canRedeem ? DateTime(2026, 12, 25) : null,
  bonusTranslations: bonus,
);
