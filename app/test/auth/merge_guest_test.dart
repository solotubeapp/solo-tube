import 'package:dio/dio.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/bootstrap.dart' show mergeGuestReliably;

import '../support/fake_server.dart';

/// Signing in to an existing account moves the guest's history into it.
void main() {
  late LocalStore local;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    local = LocalStore(await SharedPreferences.getInstance());
  });

  test('merged at once: nothing left pending', () async {
    final (api, server) = fakeApi({'POST /v1/me/merge': (204, null)});
    await mergeGuestReliably(api, local, 'guest-tok');
    expect(server.only('POST /v1/me/merge').data, {'guest_token': 'guest-tok'});
    expect(local.pendingMerge, isNull);
  });

  test('a refused token (4xx) is dropped, not retried', () async {
    final (api, server) = fakeApi({'POST /v1/me/merge': (409, apiError('already_merged'))});
    await mergeGuestReliably(api, local, 'guest-tok');
    expect(server.requests, hasLength(1));
    expect(local.pendingMerge, isNull);
  });

  test('network trouble: retried with back-off, and kept for the next launch if it never works', () {
    fakeAsync((async) {
      var calls = 0;
      final (api, _) = fakeApi({
        'POST /v1/me/merge': (RequestOptions _) {
          calls++;
          return (503, null);
        },
      });
      var done = false;
      mergeGuestReliably(api, local, 'guest-tok').then((_) => done = true);
      async.elapse(const Duration(milliseconds: 100));
      expect(calls, 1);
      expect(local.pendingMerge?.$1, 'guest-tok', reason: 'kept while trying');
      async.elapse(const Duration(seconds: 2));
      expect(calls, 2);
      async.elapse(const Duration(seconds: 4));
      expect(calls, 3);
      async.elapse(const Duration(seconds: 8));
      expect(done, isTrue);
      expect(calls, 3);
      expect(local.pendingMerge?.$1, 'guest-tok', reason: 'retried on the next launch');
    });
  });

  test('a retry that gets through clears the pending merge', () {
    fakeAsync((async) {
      var calls = 0;
      final (api, _) = fakeApi({
        'POST /v1/me/merge': (RequestOptions _) => ++calls == 1 ? (500, null) : (204, null),
      });
      mergeGuestReliably(api, local, 'guest-tok');
      async.elapse(const Duration(seconds: 3));
      expect(calls, 2);
      expect(local.pendingMerge, isNull);
    });
  });
}
