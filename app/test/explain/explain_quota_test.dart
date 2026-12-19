import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/core/entitlements.dart';
import 'package:solo_tube/features/explain/explain_sheet.dart';
import 'package:solo_tube/models/explain_dictation.dart';

import '../support/fakes.dart';

/// Quota per identity, like the server.
class _QuotaRepo extends FakeRepo {
  _QuotaRepo(this.auth);
  final FakeAuth auth;
  @override
  Future<ExplainQuota> explainQuota() async {
    return ExplainQuota(premium: false, freeLimit: 5, freeUsed: auth.state.uid == 'acct-1' ? 4 : 0);
  }
}

/// The quota can't be read (no connection).
class _OfflineRepo extends FakeRepo {
  @override
  Future<ExplainQuota> explainQuota() async => throw StateError('offline');
}

void main() {
  test('unreadable quota: the full free allowance, nothing used, until it can be read', () async {
    final e = await makeEnv(repo: _OfflineRepo());
    final q = await e.read(explainQuotaProvider.future);
    expect((q.premium, q.freeUsed, q.freeLimit), (false, 0, FreeLimits.aiExplainLifetime));
  });

  test('the AI explain counter follows the signed-in identity', () async {
    final auth = FakeAuth(state: const AuthState(AuthKind.guest, uid: 'guest-1'));
    final repo = _QuotaRepo(auth);
    final e = await makeEnv(repo: repo, auth: auth);
    e.container.listen(explainQuotaProvider, (_, _) {}); // on screen
    expect((await e.read(explainQuotaProvider.future)).freeUsed, 0);

    auth.switchTo(const AuthState(AuthKind.account, uid: 'acct-1'));
    await settle();
    expect((await e.read(explainQuotaProvider.future)).freeUsed, 4);

    // Signing out: the next guest does not see the account's numbers.
    auth.switchTo(const AuthState(AuthKind.guest, uid: 'guest-2'));
    await settle();
    expect((await e.read(explainQuotaProvider.future)).freeUsed, 0);
  });
}
