import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/core/device_identity.dart';
import 'package:solo_tube/data/api_repository.dart';
import 'package:solo_tube/data/repository.dart';
import 'package:solo_tube/models/premium.dart';

import '../support/dictation_fakes.dart';

/// Answers each request with what [answer] returns (status, body, headers).
class _Server implements HttpClientAdapter {
  _Server(this.answer);
  final (int, Object?, Map<String, String>) Function(RequestOptions) answer;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    requests.add(o);
    final (status, data, headers) = answer(o);
    return ResponseBody.fromString(
      jsonEncode(data),
      status,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
        for (final e in headers.entries) e.key: [e.value],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

(ApiRepository, _Server) api((int, Object?, Map<String, String>) Function(RequestOptions) answer, {DeviceIdentity? device}) {
  final server = _Server(answer);
  return (ApiRepository(FakeAuth(), dio: Dio()..httpClientAdapter = server, device: device), server);
}

Map<String, Object> err(String code) => {
  'error': {'code': code, 'message': code},
};

void main() {
  final tz = DateTime.now().timeZoneOffset.inMinutes;

  test('every request names the device; names are kept ASCII for the header', () async {
    final (repo, server) = api(
      (_) => (200, {'premium': false, 'device': 'free'}, const {}),
      device: const DeviceIdentity(id: 'dev-1', platform: 'ios', name: 'iPhone của Minh', appVersion: '1.2.0'),
    );
    final e = await repo.entitlement();
    expect(e.isPremium, isFalse);
    final h = server.requests.single.headers;
    expect(h['X-Device-Id'], 'dev-1');
    expect(h['X-Platform'], 'ios');
    expect(h['X-Device-Name'], isNot(contains('ủ')));
    expect(server.requests.single.path, '/v1/me/entitlement');
  });

  test('purchases: proof bodies and the server\'s refusals', () async {
    var status = 200;
    Object? body = {'premium': true, 'account_premium': true, 'device': 'ok', 'premium_until': '2027-06-18T00:00:00Z'};
    final (repo, server) = api((_) => (status, body, const {}));
    final e = await repo.verifyPurchase(const ApplePurchaseProof('jws.payload.sig'));
    expect(e.isPremium, isTrue);
    expect(server.requests.last.path, '/v1/iap/apple');
    expect(server.requests.last.data, {'signed_transaction': 'jws.payload.sig'});

    await repo.verifyPurchase(const GooglePurchaseProof(productId: 'solotube.premium.6m', purchaseToken: 'tok'));
    expect(server.requests.last.path, '/v1/iap/google');
    expect(server.requests.last.data, {'product_id': 'solotube.premium.6m', 'purchase_token': 'tok'});

    for (final (s, code, reason) in [
      (409, 'purchase_owned', PurchaseRejection.ownedElsewhere),
      (400, 'invalid_purchase', PurchaseRejection.invalid),
      (503, 'iap_unavailable', PurchaseRejection.unavailable),
    ]) {
      status = s;
      body = err(code);
      await expectLater(
        repo.verifyPurchase(const ApplePurchaseProof('x')),
        throwsA(isA<PurchaseRejectedException>().having((r) => r.reason, 'reason', reason)),
      );
    }
    // The server's own configuration (product ids, sandbox): not a verdict on the purchase.
    status = 422;
    body = err('purchase_not_accepted');
    await expectLater(
      repo.verifyPurchase(const ApplePurchaseProof('x')),
      throwsA(isA<PurchaseRejectedException>().having((r) => r.reason, 'reason', PurchaseRejection.unavailable)),
    );
    // Only invalid_purchase is a verdict; any other 400 is kept for a retry.
    status = 400;
    body = err('bad_request');
    await expectLater(repo.verifyPurchase(const ApplePurchaseProof('x')), throwsA(isA<DioException>()));
    status = 502;
    body = err('store_unavailable');
    await expectLater(repo.verifyPurchase(const ApplePurchaseProof('x')), throwsA(isA<DioException>()), reason: 'kept for a retry');
  });

  test('devices: list, remove with claim, removal limit, device limit', () async {
    var status = 200;
    Object? body = {
      'devices': [
        {'id': 'a', 'platform': 'web', 'name': 'Chrome on Mac', 'last_seen_at': '2026-12-17T10:00:00Z', 'this_device': true},
        {'id': 'b', 'platform': 'android', 'name': '', 'last_seen_at': '2026-12-01T10:00:00Z'},
      ],
      'max': 3,
      'removals_left': 2,
      'device': 'ok',
    };
    final (repo, server) = api((_) => (status, body, const {}));
    final list = await repo.devices();
    expect(list.devices, hasLength(2));
    expect(list.devices.first.thisDevice, isTrue);
    expect(list.devices.last.displayName, 'Android device');
    expect(list.removalsLeft, 2);

    await repo.removeDevice('b/1', claim: true);
    expect(server.requests.last.method, 'DELETE');
    expect(server.requests.last.uri.path, '/v1/me/devices/b%2F1');
    expect(server.requests.last.queryParameters, {'claim': '1'});

    status = 409;
    body = err('removal_limit');
    await expectLater(repo.removeDevice('b'), throwsA(isA<DeviceRemovalLimitException>()));

    body = {
      'error': {'code': 'device_limit', 'message': ''},
      'devices': {'devices': <Object>[], 'max': 3, 'removals_left': 3, 'device': 'limit'},
    };
    await expectLater(repo.claimDevice(), throwsA(isA<DeviceLimitException>().having((e) => e.devices.thisDevice, 'device', DeviceAccess.limit)));
    status = 404;
    body = err('not_found');
    await expectLater(repo.removeDevice('zz'), throwsA(isA<NotFoundException>()));

    // Removing a device to claim this one, with the limit reached on the server meanwhile.
    status = 409;
    body = {
      'error': {'code': 'device_limit', 'message': ''},
      'devices': {'devices': <Object>[], 'max': 3, 'removals_left': 1, 'device': 'limit'},
    };
    await expectLater(repo.removeDevice('b', claim: true), throwsA(isA<DeviceLimitException>().having((e) => e.devices.removalsLeft, 'removals left', 1)));
    // Any other refusal is passed on as it is.
    status = 500;
    body = err('internal');
    await expectLater(repo.claimDevice(), throwsA(isA<DioException>()));
    await expectLater(repo.removeDevice('b'), throwsA(isA<DioException>()));

    // A claim that went through: this device's Premium.
    status = 200;
    body = {'premium': true, 'account_premium': true, 'device': 'ok'};
    expect((await repo.claimDevice()).isPremium, isTrue);
  });

  test('tap translations count; the limit comes back with the quota', () async {
    var status = 200;
    Object? body = {'lemma': 'commute', 'meaning': 'đi làm'};
    var headers = {'x-translations-used': '7', 'x-translations-limit': '20', 'x-translations-bonus': '100'};
    final (repo, server) = api((_) => (status, body, headers));
    final r = await repo.translate('commute', 'vi');
    expect(r.entry.lemma, 'commute');
    expect(r.quota!.used, 7);
    expect(r.quota!.bonus, 100);
    expect(server.requests.last.queryParameters, {'lang': 'vi', 'src': 'tap', 'tz_offset': '$tz'});

    headers = {};
    expect((await repo.translate('commute', 'vi')).quota, isNull, reason: 'Premium: no counting headers');

    // Reference lookups (word list, flashcards) do not count.
    await repo.lookup('commute', 'vi');
    expect(server.requests.last.queryParameters['src'], 'ref');

    status = 429;
    body = {
      'error': {'code': 'translate_limit', 'message': ''},
      'quota': {'used': 20, 'limit': 20, 'bonus': 0, 'day': '2026-12-18'},
    };
    await expectLater(repo.translate('punctual', 'vi'), throwsA(isA<TranslateLimitException>().having((e) => e.quota.reached, 'reached', isTrue)));
    status = 404;
    body = err('not_found');
    await expectLater(repo.translate('zzz', 'vi'), throwsA(isA<NotFoundException>()));
  });

  test('quota and detailed stats', () async {
    var status = 200;
    Object? body = {'used': 3, 'limit': 20, 'bonus': 0, 'premium': false, 'day': '2026-12-18'};
    final (repo, server) = api((_) => (status, body, const {}));
    final q = await repo.translationQuota();
    expect(q.used, 3);
    expect(q.reached, isFalse);
    expect(server.requests.last.queryParameters, {'tz_offset': '$tz'});

    body = {
      'days': [
        {'day': '2026-12-17', 'watch_sec': 600, 'reviews': 10, 'correct': 8, 'saved': 2},
      ],
      'words_saved': 40,
      'words_learned': 12,
      'reviews': 10,
      'correct': 8,
      'watch_sec': 600,
    };
    final s = await repo.stats(30, 420);
    expect(server.requests.last.queryParameters, {'days': '30', 'tz_offset': '420'});
    expect(s.days.single.watchSec, 600);
    expect(s.accuracy, 0.8);
    expect(s.wordsLearned, 12);

    status = 403;
    body = err('premium_required');
    await expectLater(repo.stats(30, 420), throwsA(isA<PremiumRequiredException>()));
  });
}
