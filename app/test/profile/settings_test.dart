import 'dart:io';

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/core/site_links.dart';
import 'package:solo_tube/data/repository.dart';

import '../support/fakes.dart';
import '../support/harness.dart';

const _account = AuthState(AuthKind.account, uid: 'u1', email: 'lan@example.com');

Future<void> scrollTo(WidgetTester tester, Finder f) async {
  await tester.scrollUntilVisible(f, 200, scrollable: find.byType(Scrollable).first);
  await tester.pumpAndSettle();
}

void main() {
  final opened = <Uri>[];
  late Future<bool> Function(Uri) original;
  setUp(() {
    opened.clear();
    original = externalUrlOpener;
    externalUrlOpener = (u) async {
      opened.add(u);
      return true;
    };
  });
  tearDown(() => externalUrlOpener = original);

  group('Delete account (review #3)', () {
    Future<(Harness, FakeAuth)> open(
      WidgetTester tester, {
      Object? error,
      List<Object?> errors = const [],
      bool light = false,
      bool apple = false,
      List<Object?> appleCodes = const [],
    }) async {
      final auth = FakeAuth(state: _account)
        ..apple = apple
        ..appleCodes.addAll(appleCodes);
      final repo = FakeRepo()
        ..deleteAccountError = error
        ..deleteAccountErrors.addAll(errors);
      final h = await pumpApp(tester, location: '/settings', auth: auth, repo: repo, light: light, prefs: {'onboarded': true, 'level': 6.0});
      await scrollTo(tester, find.byKey(const ValueKey('settings-delete-account')));
      await tester.tap(find.byKey(const ValueKey('settings-delete-account')));
      await tester.pumpAndSettle();
      expect(find.text('Delete everything?'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing, reason: 'review #22: the app’s own sheet, not a stock dialog');
      return (h, auth);
    }

    testWidgets('a failed delete keeps the learner signed in, says so and offers to try again', (tester) async {
      final (h, auth) = await open(tester, error: offlineError());
      await tester.tap(find.byKey(const ValueKey('delete-account-confirm')));
      await tester.pumpAndSettle();
      expect(h.repo.deleteAccountCalls, 1);
      expect(find.text('Couldn’t delete your account. Check your connection and try again.'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
      expect(auth.signOuts, 0, reason: 'never signed out on a failure');
      expect(h.local.onboarded, isTrue, reason: 'nothing on the device is wiped');
      expect(find.text('route:welcome'), findsNothing);

      // Back online: the retry deletes, then signs out and goes to Welcome.
      h.repo.deleteAccountError = null;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(h.repo.deleteAccountCalls, 2);
      expect(auth.signOuts, 1);
      expect(find.text('route:welcome'), findsOneWidget);
    });

    testWidgets('a server error is a failure too (5xx)', (tester) async {
      final (h, auth) = await open(tester, error: httpError(503));
      await tester.tap(find.byKey(const ValueKey('delete-account-confirm')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Couldn’t delete your account'), findsOneWidget);
      expect(auth.signOuts, 0);
      // Cancel: still in Settings, still signed in.
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Delete everything?'), findsNothing);
      expect(find.byKey(const ValueKey('settings-delete-account')), findsOneWidget);
      expect(h.repo.deleteAccountCalls, 1);
    });

    testWidgets('success: signed out, local state reset, Welcome', (tester) async {
      final (h, auth) = await open(tester, light: true);
      await tester.tap(find.byKey(const ValueKey('delete-account-confirm')));
      await tester.pumpAndSettle();
      expect(h.repo.deleteAccountCalls, 1);
      expect(auth.signOuts, 1);
      expect(find.text('route:welcome'), findsOneWidget);
    });

    group('Sign in with Apple (guideline 5.1.1(v))', () {
      Future<void> confirm(WidgetTester tester, [String label = 'Delete account']) async {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      for (final light in [false, true]) {
        testWidgets('Apple account: confirms with Apple, sends the code, then signs out (${light ? 'light' : 'dark'})', (tester) async {
          final (h, auth) = await open(tester, apple: true, appleCodes: ['code-1'], light: light);
          await confirm(tester);
          expect(auth.appleConfirms, 1);
          expect(h.repo.deleteAccountCodes, ['code-1']);
          expect(auth.signOuts, 1);
          expect(find.text('route:welcome'), findsOneWidget);
        });
      }

      testWidgets('409 apple_reauth_required: asks Apple, retries with the code, then Welcome', (tester) async {
        final (h, auth) = await open(tester, errors: [const AccountDeletionException(AccountDeletionFailure.appleReauthRequired)], appleCodes: ['code-1']);
        await confirm(tester);
        expect(h.repo.deleteAccountCodes, [null, 'code-1']);
        expect(auth.signOuts, 1);
        expect(find.text('route:welcome'), findsOneWidget);
      });

      testWidgets('cancelling Apple keeps the account and explains; Try again asks Apple again', (tester) async {
        final (h, auth) = await open(tester, apple: true, appleCodes: [null, 'code-2']);
        await confirm(tester);
        expect(h.repo.deleteAccountCalls, 0);
        expect(find.textContaining('quick confirmation with Apple'), findsOneWidget);
        expect(auth.signOuts, 0);
        await confirm(tester, 'Try again');
        expect(h.repo.deleteAccountCodes, ['code-2']);
        expect(find.text('route:welcome'), findsOneWidget);
      });

      testWidgets('400 apple_code_invalid: asks to confirm again, and Try again gets a fresh code', (tester) async {
        final (h, auth) = await open(
          tester,
          apple: true,
          appleCodes: ['code-1', 'code-2'],
          errors: [const AccountDeletionException(AccountDeletionFailure.appleCodeInvalid)],
        );
        await confirm(tester);
        expect(find.text('The confirmation with Apple expired. Tap Try again to confirm with Apple again.'), findsOneWidget);
        expect(auth.signOuts, 0);
        expect(find.text('route:welcome'), findsNothing);
        await confirm(tester, 'Try again');
        expect(h.repo.deleteAccountCodes, ['code-1', 'code-2']);
        expect(auth.signOuts, 1);
        expect(find.text('route:welcome'), findsOneWidget);
      });

      testWidgets('502 apple_revoke_failed: error, still signed in, Try again', (tester) async {
        final (h, auth) = await open(
          tester,
          apple: true,
          appleCodes: ['code-1', 'code-2'],
          errors: [const AccountDeletionException(AccountDeletionFailure.appleRevokeFailed)],
        );
        await confirm(tester);
        expect(find.textContaining('Couldn’t reach Apple'), findsOneWidget);
        expect(find.text('Try again'), findsOneWidget);
        expect(auth.signOuts, 0);
        expect(h.local.onboarded, isTrue);
        await confirm(tester, 'Try again');
        expect(h.repo.deleteAccountCodes, ['code-1', 'code-2']);
        expect(find.text('route:welcome'), findsOneWidget);
      });

      testWidgets('500 delete_failed after Apple: error, Try again goes without asking Apple again', (tester) async {
        final (h, auth) = await open(
          tester,
          apple: true,
          appleCodes: ['code-1'],
          errors: [const AccountDeletionException(AccountDeletionFailure.deleteFailed)],
        );
        await confirm(tester);
        expect(find.text('Couldn’t delete your account. Check your connection and try again.'), findsOneWidget);
        expect(auth.signOuts, 0);
        await confirm(tester, 'Try again');
        expect(h.repo.deleteAccountCodes, ['code-1', null]);
        expect(auth.appleConfirms, 1);
        expect(find.text('route:welcome'), findsOneWidget);
      });

      testWidgets('502 auth_delete_failed: says the data is gone, stays signed in until the retry finishes', (tester) async {
        final (h, auth) = await open(tester, errors: [const AccountDeletionException(AccountDeletionFailure.signInDeleteFailed)]);
        await confirm(tester);
        expect(find.textContaining('Your data was deleted'), findsOneWidget);
        expect(auth.signOuts, 0);
        expect(find.text('route:welcome'), findsNothing);
        await confirm(tester, 'Try again');
        expect(h.repo.deleteAccountCalls, 2);
        expect(auth.signOuts, 1);
        expect(find.text('route:welcome'), findsOneWidget);
      });
    });

    testWidgets('Cancel deletes nothing', (tester) async {
      final (h, auth) = await open(tester);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(h.repo.deleteAccountCalls, 0);
      expect(auth.signOuts, 0);
    });

    testWidgets('the Delete row is a button for screen readers (review #12)', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpApp(tester, location: '/settings', auth: FakeAuth(state: _account));
      await scrollTo(tester, find.byKey(const ValueKey('settings-delete-account')));
      final node = tester.getSemantics(find.byKey(const ValueKey('settings-delete-account')));
      expect(node.flagsCollection.isButton, isTrue);
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      handle.dispose();
    });
  });

  group('About (review #9)', () {
    for (final light in [false, true]) {
      testWidgets('Terms, Privacy, Support open the site; the version is shown (${light ? 'light' : 'dark'})', (tester) async {
        await pumpApp(tester, location: '/settings', light: light);
        await scrollTo(tester, find.text('Version'));
        expect(find.text('ABOUT'), findsOneWidget);
        expect(find.text(appVersionLabel), findsOneWidget);
        for (final (key, path) in [('settings-terms', '/terms'), ('settings-privacy', '/privacy'), ('settings-support', '/support')]) {
          await tester.tap(find.byKey(ValueKey(key)));
          await tester.pump();
          expect(opened.last, Uri.parse('https://solotube-preview.web.app$path'));
        }
        expect(tester.takeException(), isNull);
      });
    }

    test('the version shown matches pubspec.yaml', () {
      final pubspec = RegExp(r'^version:\s*(\S+)', multiLine: true).firstMatch(File('pubspec.yaml').readAsStringSync())!.group(1);
      expect(appVersionRaw, pubspec, reason: 'keep the APP_VERSION default in site_links.dart in step with pubspec.yaml');
      expect(appVersionLabel, '0.1.0 (1)');
    });
  });
}
