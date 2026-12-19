import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/core/growth.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/growth_repository.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/data/repository.dart';
import 'package:solo_tube/models/growth.dart';

import '../support/fakes.dart' show FakeAuth;
import 'fakes.dart';

/// Answers from a "METHOD path" -> (status, JSON) table and records requests.
class _Server implements HttpClientAdapter {
  _Server(this.answers);
  final Map<String, (int, Object?)> answers;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    requests.add(o);
    final a =
        answers['${o.method} ${o.uri.path}'] ??
        (
          404,
          {
            'error': {'code': 'not_found'},
          },
        );
    return ResponseBody.fromString(
      jsonEncode(a.$2),
      a.$1,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

ApiGrowthRepository _api(_Server s) => ApiGrowthRepository(Dio(BaseOptions(baseUrl: 'https://api.test'))..httpClientAdapter = s);

void main() {
  group('invite codes', () {
    test('typed codes are normalised like on the server', () {
      expect(normalizeInviteCode(' minh-4k7 '), 'MINH4K7');
      expect(normalizeInviteCode('ab c d'), 'ABCD');
      expect(normalizeInviteCode('abc'), isNull);
      expect(normalizeInviteCode('ab\$cd'), isNull);
      expect(normalizeInviteCode('A' * 17), isNull);
    });

    test('a pasted invite link gives its code', () {
      expect(inviteCodeFrom('Join me! https://watchsolotube.com/i/minh4k7'), 'MINH4K7');
      expect(inviteCodeFrom('solotube-preview.web.app/i/ABCD234?x=1'), 'ABCD234');
      expect(inviteCodeFrom('MINH4K7'), 'MINH4K7');
      expect(inviteCodeFrom('hello, there'), isNull);
    });

    test('every refusal has a sentence for the learner', () {
      for (final code in [
        'sign_in_required',
        'unknown_code',
        'own_code',
        'already_redeemed',
        'too_late',
        'same_device',
        'device_used',
        'reciprocal',
        'rate_limited',
        'offline',
        'x',
      ]) {
        expect(RedeemException(code).message, isNotEmpty);
      }
      expect(const RedeemException('too_late').message, contains('7 days'));
    });
  });

  group('share targets', () {
    test('paths match the server and the app routes', () {
      expect(const VideoShare('vid00000001', at: 95).path, '/watch/vid00000001?t=95');
      expect(const VideoShare('vid00000001').path, '/watch/vid00000001');
      expect(const SentenceShare('vid00000001', cue: 4, startSec: 12.7).path, '/watch/vid00000001?t=12');
      expect(const ClipShare('c1').path, '/clip/c1');
      expect(const WordShare('look up').path, '/search?q=look+up');
      expect(const WordShare('commute', videoId: 'vid00000001', at: 3).path, '/watch/vid00000001?t=3');
      expect(const StreakShare(tzOffsetMinutes: 420).path, '/home');
    });

    test('request bodies carry ids only, never card text', () {
      expect(const SentenceShare('v', cue: 4, startSec: 1).toJson(), {'kind': 'sentence', 'video_id': 'v', 'cue': 4});
      expect(const WordShare('commute').toJson(), {'kind': 'word', 'word': 'commute'});
      expect(const StreakShare(tzOffsetMinutes: 420).toJson(), {'kind': 'streak', 'tz_offset': 420});
    });

    test('equal targets are one key (one link request per card)', () {
      expect(const ClipShare('a'), const ClipShare('a'));
      expect(const ClipShare('a').hashCode, const ClipShare('a').hashCode);
      expect(const ClipShare('a') == const ClipShare('b'), isFalse);
    });

    test('static preview: a clip link uses a short, stable id (no 3-line UUID on the card)', () async {
      const uuid = '78cfefdd-841b-59f9-a18a-f0e405436ccb';
      expect(shortClipId(uuid), '78cfefdd841b');
      expect(shortClipId('c1'), 'c1', reason: 'other ids are kept');
      expect(const ClipShare(uuid).shortPath, '/clip/78cfefdd841b');
      expect(const ClipShare(uuid).path, '/clip/$uuid', reason: 'the server is still asked with the full id');
      expect(clipIdMatches(uuid, '78cfefdd841b'), isTrue);
      expect(clipIdMatches(uuid, uuid), isTrue);
      expect(clipIdMatches(uuid, '78cfefdd841c'), isFalse);
      expect(clipIdMatches(uuid, '78cfefdd'), isFalse, reason: 'only the 12-digit form');
      final url = await const StaticGrowthRepository(base: 'https://solotube-preview.web.app').shareUrl(const ClipShare(uuid));
      expect(url.display, 'solotube-preview.web.app/clip/78cfefdd841b');
      expect(url.short, isFalse);
      final word = await const StaticGrowthRepository(base: 'https://solotube-preview.web.app').shareUrl(const VideoShare('vid00000001'));
      expect(url.display.length, lessThanOrEqualTo(word.display.length), reason: 'as short as a video link');
    });

    test('links are printed without the scheme', () {
      expect(const ShareUrl('https://watchsolotube.com/s/Ab3dE6gH').display, 'watchsolotube.com/s/Ab3dE6gH');
      expect(longShareUrl('/clip/c1', base: 'https://host/preview/').url, 'https://host/preview/clip/c1');
    });
  });

  group('API client', () {
    test('referral, redeem with the install id, links', () async {
      final s = _Server({
        'GET /v1/referral': (
          200,
          {
            'code': 'MINH4K7',
            'url': 'https://solo.test/i/MINH4K7',
            'joined': 1,
            'rewarded': 1,
            'bonus_earned': 100,
            'reward': 100,
            'max_rewarded': 50,
            'friends': [
              {'name': 'Linh', 'joined_at': '2026-12-01T00:00:00Z', 'rewarded': true},
            ],
            'redeemed': null,
            'can_redeem': true,
            'redeem_until': '2026-12-25T00:00:00Z',
            'bonus_translations': 100,
          },
        ),
        'POST /v1/referral/redeem': (
          200,
          {
            'redeemed': {'code': 'ABCD234', 'inviter_name': 'Linh', 'bonus': 100, 'redeemed_at': '2026-12-18T00:00:00Z', 'inviter_rewarded': true},
            'already': false,
            'bonus_translations': 200,
          },
        ),
        'POST /v1/links': (200, {'id': 'Ab3dE6gH', 'url': 'https://solo.test/s/Ab3dE6gH', 'path': '/watch/v?t=2'}),
        'GET /v1/links/Ab3dE6gH': (200, {'id': 'Ab3dE6gH', 'kind': 'sentence', 'path': '/watch/v?t=2'}),
      });
      final api = _api(s);
      final info = await api.referral();
      expect(info.code, 'MINH4K7');
      expect(info.friends.single.name, 'Linh');
      expect(info.canRedeem, isTrue);
      expect(info.bonusTranslations, 100);

      final r = await api.redeem('ABCD234', deviceId: 'install-1');
      expect(r.redemption.inviterName, 'Linh');
      expect(r.bonusTranslations, 200);
      expect(s.requests.last.headers['X-Device-Id'], 'install-1');
      expect(s.requests.last.data, {'code': 'ABCD234'});

      final u = await api.shareUrl(const SentenceShare('v', cue: 2, startSec: 2));
      expect(u.short, isTrue);
      expect(u.url, 'https://solo.test/s/Ab3dE6gH');
      expect((await api.resolve('Ab3dE6gH')).path, '/watch/v?t=2');
      await expectLater(api.resolve('nope0000'), throwsA(isA<NotFoundException>()));
    });

    test('refusals keep the server code', () async {
      final api = _api(
        _Server({
          'POST /v1/referral/redeem': (
            409,
            {
              'error': {'code': 'same_device', 'message': 'x'},
            },
          ),
          'GET /v1/referral': (
            403,
            {
              'error': {'code': 'sign_in_required'},
            },
          ),
        }),
      );
      await expectLater(api.redeem('ABCD234', deviceId: 'd'), throwsA(isA<RedeemException>().having((e) => e.code, 'code', 'same_device')));
      await expectLater(api.referral(), throwsA(isA<RedeemException>().having((e) => e.code, 'code', 'sign_in_required')));
      final limited = _api(
        _Server({
          'POST /v1/referral/redeem': (
            429,
            {
              'error': {'code': 'rate_limited'},
            },
          ),
        }),
      );
      await expectLater(limited.redeem('ABCD234', deviceId: 'd'), throwsA(isA<RedeemException>().having((e) => e.code, 'code', 'rate_limited')));
    });

    test('the static preview has no invites and uses long links on its own site', () async {
      const repo = StaticGrowthRepository(base: 'https://preview.test/');
      expect(repo.online, isFalse);
      await expectLater(repo.referral(), throwsA(isA<GrowthUnavailableException>()));
      await expectLater(repo.redeem('ABCD234', deviceId: 'd'), throwsA(isA<GrowthUnavailableException>()));
      final u = await repo.shareUrl(const ClipShare('c1'));
      expect(u.url, 'https://preview.test/clip/c1');
      expect(u.short, isFalse);
    });
  });

  group('providers', () {
    Future<ProviderContainer> container({Map<String, Object> prefs = const {}, FakeGrowth? growth, AuthState? auth}) async {
      SharedPreferences.setMockInitialValues(prefs);
      final local = LocalStore(await SharedPreferences.getInstance());
      final c = ProviderContainer(
        overrides: [
          localStoreProvider.overrideWithValue(local),
          authServiceProvider.overrideWithValue(FakeAuth(state: auth ?? const AuthState(AuthKind.account, uid: 'u1'))),
          growthRepositoryProvider.overrideWithValue(growth ?? FakeGrowth()),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    test('a pending invite left by the web landing page is read; stale or bad ones are dropped', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      var c = await container(
        prefs: {
          'pending_invite': jsonEncode({'code': 'minh4k7', 'at': now}),
        },
      );
      expect(c.read(pendingInviteProvider)?.code, 'MINH4K7');

      c = await container(
        prefs: {
          'pending_invite': jsonEncode({'code': 'MINH4K7', 'at': now - const Duration(days: 8).inMilliseconds}),
        },
      );
      expect(c.read(pendingInviteProvider), isNull);
      c = await container(prefs: {'pending_invite': '{"code": "<b>", "at": 1}'});
      expect(c.read(pendingInviteProvider), isNull);
      c = await container(prefs: {'pending_invite': 'not json'});
      expect(c.read(pendingInviteProvider), isNull);
    });

    test('claiming clears the pending code and reloads; a final refusal clears it too', () async {
      final g = FakeGrowth();
      final c = await container(growth: g);
      await c.read(pendingInviteProvider.notifier).set('https://solo.test/i/abcd234');
      expect(c.read(pendingInviteProvider)?.code, 'ABCD234');
      await c.read(referralProvider.future);
      final r = await c.read(referralProvider.notifier).redeem('ABCD234');
      expect(r.redemption.bonus, 100);
      expect(g.redeemed.single.$2, isNotEmpty, reason: 'the install id goes with the claim');
      expect(c.read(pendingInviteProvider), isNull);
      expect(c.read(referralProvider).value?.redeemed?.code, 'ABCD234');

      await c.read(pendingInviteProvider.notifier).set('ZZZZ234');
      g.redeemError = 'unknown_code';
      await expectLater(c.read(referralProvider.notifier).redeem('ZZZZ234'), throwsA(isA<RedeemException>()));
      expect(c.read(pendingInviteProvider)?.code, 'ZZZZ234', reason: 'a mistyped code can be fixed');
      g.redeemError = 'same_device';
      await expectLater(c.read(referralProvider.notifier).redeem('ZZZZ234'), throwsA(isA<RedeemException>()));
      expect(c.read(pendingInviteProvider), isNull, reason: 'retrying cannot help');
    });

    test('guests and the static preview have no referral data', () async {
      var c = await container(auth: const AuthState(AuthKind.guest, uid: 'g'));
      expect(await c.read(referralProvider.future), isNull);
      c = await container(growth: FakeGrowth(online: false));
      expect(await c.read(referralProvider.future), isNull);
    });

    test("an account whose token is still a guest's reads as a guest", () async {
      final c = await container(growth: _RefusingGrowth());
      expect(await c.read(referralProvider.future), isNull);
    });

    test('a share link falls back to the long link when the server is unreachable', () async {
      final g = FakeGrowth()..linksOffline = true;
      final c = await container(growth: g);
      final sub = c.listen(shareUrlProvider(const ClipShare('c1')), (_, _) {});
      addTearDown(sub.close);
      final u = await c.read(shareUrlProvider(const ClipShare('c1')).future);
      expect(u.short, isFalse);
      expect(u.url, endsWith('/clip/c1'));
    });
  });
}

/// The server answers 403: the token is still a guest's.
class _RefusingGrowth extends FakeGrowth {
  @override
  Future<ReferralInfo> referral() async => throw const RedeemException('sign_in_required');
}
