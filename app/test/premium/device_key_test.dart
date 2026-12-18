import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/core/device_identity.dart';
import 'package:solo_tube/data/api_repository.dart';
import 'package:solo_tube/data/local_store.dart';

import '../support/dictation_fakes.dart';

class _Server implements HttpClientAdapter {
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    requests.add(o);
    return ResponseBody.fromString(
      jsonEncode({'lemma': 'zebra', 'ipa_us': '/ˈziːbrə/'}),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  test('the install key is made once, kept, and sent with the device id', () async {
    SharedPreferences.setMockInitialValues({});
    final local = LocalStore(await SharedPreferences.getInstance());
    final key = local.deviceKey;
    expect(key.length, greaterThanOrEqualTo(40), reason: '32 random bytes');
    expect(local.deviceKey, key);
    expect(local.deviceKey, isNot(local.deviceId));

    final server = _Server();
    final repo = ApiRepository(
      FakeAuth(),
      dio: Dio()..httpClientAdapter = server,
      device: DeviceIdentity(id: local.deviceId, key: key, platform: 'web', name: 'Chrome on Mac'),
    );
    await repo.lookup('zebra', 'vi');
    final h = server.requests.single.headers;
    expect(h['X-Device-Id'], local.deviceId);
    expect(h['X-Device-Key'], key);
  });

  test('pronunciation asks for audio only; other reference lookups count as translations', () async {
    final server = _Server();
    final repo = ApiRepository(FakeAuth(), dio: Dio()..httpClientAdapter = server);
    await repo.lookup('zebra', 'vi', audioOnly: true);
    expect(server.requests.last.queryParameters['src'], 'audio');
    await repo.lookup('zebra', 'vi');
    expect(server.requests.last.queryParameters['src'], 'ref');
    expect(server.requests.last.queryParameters['tz_offset'], '${DateTime.now().timeZoneOffset.inMinutes}');
  });
}
