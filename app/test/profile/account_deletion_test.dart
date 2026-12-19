import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/data/api_repository.dart';
import 'package:solo_tube/data/repository.dart';
import 'package:solo_tube/features/profile/account_deletion.dart';

import '../support/fakes.dart';

/// Answers DELETE /v1/me with the next (status, body) and records the request bodies.
class _Server implements HttpClientAdapter {
  _Server(this.answers);
  final List<(int, Object?)> answers;
  final bodies = <Object?>[];
  final methods = <String>[];

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    methods.add('${o.method} ${o.path}');
    bodies.add(o.data);
    final (status, data) = answers.removeAt(0);
    return ResponseBody.fromString(
      data == null ? '' : jsonEncode(data),
      status,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Map<String, Object> _err(String code) => {
  'error': {'code': code, 'message': code},
};

AccountDeletionException _fail(AccountDeletionFailure f) => AccountDeletionException(f);

void main() {
  group('ApiRepository.deleteAccount (DELETE /v1/me)', () {
    (ApiRepository, _Server) api(List<(int, Object?)> answers) {
      final server = _Server(answers);
      return (ApiRepository(FakeAuth(), dio: Dio()..httpClientAdapter = server), server);
    }

    test('204: no body without an Apple code; the code goes in the JSON body', () async {
      final (repo, server) = api([(204, null), (204, null)]);
      await repo.deleteAccount();
      await repo.deleteAccount(appleAuthorizationCode: 'c-1');
      expect(server.methods, ['DELETE /v1/me', 'DELETE /v1/me']);
      expect(server.bodies, [
        null,
        {'apple_authorization_code': 'c-1'},
      ]);
    });

    for (final (status, code, failure) in [
      (409, 'apple_reauth_required', AccountDeletionFailure.appleReauthRequired),
      (400, 'apple_code_invalid', AccountDeletionFailure.appleCodeInvalid),
      (502, 'apple_revoke_failed', AccountDeletionFailure.appleRevokeFailed),
      (500, 'delete_failed', AccountDeletionFailure.deleteFailed),
      (502, 'auth_delete_failed', AccountDeletionFailure.signInDeleteFailed),
    ]) {
      test('$status $code is ${failure.name}', () async {
        final (repo, _) = api([(status, _err(code))]);
        await expectLater(repo.deleteAccount(), throwsA(isA<AccountDeletionException>().having((e) => e.failure, 'failure', failure)));
      });
    }

    test('an unnamed error stays a DioException', () async {
      final (repo, _) = api([(503, _err('unavailable'))]);
      await expectLater(repo.deleteAccount(), throwsA(isA<DioException>()));
    });
  });

  group('AccountDeletion', () {
    test('not Apple: one request without a code, Apple never asked', () async {
      final auth = FakeAuth();
      final repo = FakeRepo();
      await AccountDeletion(repo, auth).run();
      expect(repo.deleteAccountCodes, [null]);
      expect(auth.appleConfirms, 0);
    });

    test('Apple account: confirms with Apple first and sends the code', () async {
      final auth = FakeAuth()
        ..apple = true
        ..appleCodes.add('code-1');
      final repo = FakeRepo();
      await AccountDeletion(repo, auth).run();
      expect(auth.appleConfirms, 1);
      expect(repo.deleteAccountCodes, ['code-1']);
    });

    test('409 apple_reauth_required: confirms with Apple and retries once with the code', () async {
      final auth = FakeAuth()..appleCodes.add('code-1');
      final repo = FakeRepo()..deleteAccountErrors.add(_fail(AccountDeletionFailure.appleReauthRequired));
      await AccountDeletion(repo, auth).run();
      expect(repo.deleteAccountCodes, [null, 'code-1']);
      expect(auth.appleConfirms, 1);
    });

    test('cancelling Apple sends nothing; Try again asks Apple again', () async {
      final auth = FakeAuth()
        ..apple = true
        ..appleCodes.addAll([null, 'code-2']);
      final repo = FakeRepo();
      final d = AccountDeletion(repo, auth);
      await expectLater(d.run(), throwsA(isA<AppleConfirmCancelled>()));
      expect(repo.deleteAccountCalls, 0);
      await d.run();
      expect(repo.deleteAccountCodes, ['code-2']);
    });

    test('cancelling Apple after a 409 deletes nothing', () async {
      final auth = FakeAuth()..appleCodes.add(null);
      final repo = FakeRepo()..deleteAccountErrors.add(_fail(AccountDeletionFailure.appleReauthRequired));
      await expectLater(AccountDeletion(repo, auth).run(), throwsA(isA<AppleConfirmCancelled>()));
      expect(repo.deleteAccountCodes, [null]);
    });

    test('Apple sign-in failing is an AuthException with its message', () async {
      final auth = FakeAuth()
        ..apple = true
        ..appleCodes.add(const AuthException('Apple sign-in failed. Please try again.'));
      final repo = FakeRepo();
      final d = AccountDeletion(repo, auth);
      Object? error;
      try {
        await d.run();
      } catch (e) {
        error = e;
      }
      expect(AccountDeletion.errorText(error!), 'Apple sign-in failed. Please try again.');
      expect(repo.deleteAccountCalls, 0);
    });

    for (final f in [AccountDeletionFailure.appleCodeInvalid, AccountDeletionFailure.appleRevokeFailed]) {
      test('${f.name}: the retry gets a fresh Apple code', () async {
        final auth = FakeAuth()
          ..apple = true
          ..appleCodes.addAll(['code-1', 'code-2']);
        final repo = FakeRepo()..deleteAccountErrors.add(_fail(f));
        final d = AccountDeletion(repo, auth);
        await expectLater(d.run(), throwsA(isA<AccountDeletionException>()));
        await d.run();
        expect(repo.deleteAccountCodes, ['code-1', 'code-2']);
        expect(auth.appleConfirms, 2);
      });
    }

    for (final f in [AccountDeletionFailure.deleteFailed, AccountDeletionFailure.signInDeleteFailed]) {
      test('${f.name} after Apple succeeded: the retry goes without asking Apple again', () async {
        final auth = FakeAuth()
          ..apple = true
          ..appleCodes.add('code-1');
        final repo = FakeRepo()..deleteAccountErrors.add(_fail(f));
        final d = AccountDeletion(repo, auth);
        await expectLater(d.run(), throwsA(isA<AccountDeletionException>()));
        await d.run();
        expect(repo.deleteAccountCodes, ['code-1', null]);
        expect(auth.appleConfirms, 1);
      });
    }

    test('offline after sending a code: retry without one, and a 409 then asks Apple again', () async {
      final auth = FakeAuth()
        ..apple = true
        ..appleCodes.addAll(['code-1', 'code-2']);
      final repo = FakeRepo()..deleteAccountErrors.addAll([offlineError(), _fail(AccountDeletionFailure.appleReauthRequired)]);
      final d = AccountDeletion(repo, auth);
      await expectLater(d.run(), throwsA(isA<DioException>()));
      await d.run();
      expect(repo.deleteAccountCodes, ['code-1', null, 'code-2']);
    });

    test('error texts', () {
      expect(AccountDeletion.errorText(const AppleConfirmCancelled()), contains('confirmation with Apple'));
      expect(AccountDeletion.errorText(_fail(AccountDeletionFailure.appleCodeInvalid)), contains('expired'));
      expect(AccountDeletion.errorText(_fail(AccountDeletionFailure.appleRevokeFailed)), contains('reach Apple'));
      expect(AccountDeletion.errorText(_fail(AccountDeletionFailure.signInDeleteFailed)), contains('Your data was deleted'));
      expect(AccountDeletion.errorText(_fail(AccountDeletionFailure.deleteFailed)), 'Couldn’t delete your account. Check your connection and try again.');
      expect(AccountDeletion.errorText(offlineError()), 'Couldn’t delete your account. Check your connection and try again.');
    });
  });
}
