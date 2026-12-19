import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/core/connectivity.dart';

import '../support/fake_browser.dart';
import '../support/fake_server.dart';

/// A server that cannot be reached.
class _Unreachable implements HttpClientAdapter {
  int calls = 0;
  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    calls++;
    throw DioException.connectionError(requestOptions: o, reason: 'Failed host lookup');
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  group('the server probe', () {
    test('any HTTP answer, even an error status, means the server is reachable', () async {
      final server = FakeServer({'GET /healthz': (503, null)});
      final c = ProviderContainer(overrides: [networkProbeDioProvider.overrideWithValue(Dio()..httpClientAdapter = server)]);
      addTearDown(c.dispose);
      expect(await c.read(networkProbeProvider)(), isTrue);
      expect(server.last.uri.path, endsWith('/healthz'));
      expect(server.last.headers['Cache-Control'], 'no-cache');
      expect(server.last.responseType, ResponseType.plain);
    });

    test('no answer at all means offline', () async {
      final c = ProviderContainer(overrides: [networkProbeDioProvider.overrideWithValue(Dio()..httpClientAdapter = _Unreachable())]);
      addTearDown(c.dispose);
      expect(await c.read(networkProbeProvider)(), isFalse);
    });

    test('the probe client takes every status as an answer and gives up after 5 seconds', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final o = c.read(networkProbeDioProvider).options;
      expect(o.connectTimeout, const Duration(seconds: 5));
      expect(o.receiveTimeout, const Duration(seconds: 5));
      expect(o.validateStatus(500), isTrue);
    });
  });

  test('a browser that starts offline is offline at once and probes until the server answers', () {
    fakeAsync((async) {
      useWeb(host: FakeBrowserHost()..onLine = false);
      var answers = false;
      var probes = 0;
      final c = ProviderContainer(
        overrides: [
          networkProbeProvider.overrideWithValue(() async {
            probes++;
            return answers;
          }),
        ],
      );
      c.listen(networkStatusProvider, (_, _) {});
      expect(c.read(networkStatusProvider).online, isFalse);
      async.elapse(const Duration(seconds: 5));
      expect(probes, 1);
      expect(c.read(networkStatusProvider).online, isFalse);
      answers = true;
      async.elapse(const Duration(seconds: 10));
      expect(probes, 2);
      expect(c.read(networkStatusProvider).online, isTrue);
      c.dispose();
    });
  });
}
