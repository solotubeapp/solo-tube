import 'dart:async';

import 'package:dio/dio.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:mocktail/mocktail.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/auth/firebase_auth_service.dart';

import '../support/fake_browser.dart';
import '../support/fake_server.dart';

class _MockAuth extends Mock implements FirebaseAuth {}

class _MockUser extends Mock implements User {}

class _MockCred extends Mock implements UserCredential {}

class _MockInfo extends Mock implements UserInfo {}

/// google_sign_in's platform side: [next] is what the account picker does.
class _FakeGoogle extends GoogleSignInPlatform {
  Object? next = 'google-id-token';
  InitParameters? init_;
  int inits = 0;
  Object? initError;

  @override
  Future<void> init(InitParameters params) async {
    inits++;
    init_ = params;
    final e = initError;
    if (e != null) {
      initError = null;
      throw e;
    }
  }

  @override
  Future<AuthenticationResults> authenticate(AuthenticateParameters params) async {
    final n = next;
    if (n is Exception) throw n;
    return AuthenticationResults(
      user: const GoogleSignInUserData(email: 'a@b.c', id: 'g1'),
      authenticationTokens: AuthenticationTokenData(idToken: n as String?),
    );
  }

  @override
  Future<AuthenticationResults?>? attemptLightweightAuthentication(AttemptLightweightAuthenticationParameters params) => null;
  @override
  bool supportsAuthenticate() => true;
  @override
  bool authorizationRequiresUserInteraction() => false;
  @override
  Future<ClientAuthorizationTokenData?> clientAuthorizationTokensForScopes(ClientAuthorizationTokensForScopesParameters params) async => null;
  @override
  Future<ServerAuthorizationTokenData?> serverAuthorizationTokensForScopes(ServerAuthorizationTokensForScopesParameters params) async => null;
  @override
  Future<void> signOut(SignOutParams params) async {}
  @override
  Future<void> disconnect(DisconnectParams params) async {}
}

const _appleChannel = MethodChannel('com.aboutyou.dart_packages.sign_in_with_apple');

/// What Sign in with Apple answers: a code, or a PlatformException code to throw.
void _apple(TestWidgetsFlutterBinding b, {String? code, String? error, List<Object?>? requests}) {
  b.defaultBinaryMessenger.setMockMethodCallHandler(_appleChannel, (call) async {
    requests?.add(call.arguments);
    if (error != null) throw PlatformException(code: error);
    return {'type': 'appleid', 'authorizationCode': code, 'identityToken': 'apple-id-token'};
  });
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    registerFallbackValue(GoogleAuthProvider.credential(idToken: 'x'));
    registerFallbackValue(GoogleAuthProvider());
  });

  late _MockAuth fb;
  late _MockUser guest;
  final merged = <String>[];

  FirebaseAuthService service({Dio? dio}) => FirebaseAuthService(auth: fb, dio: dio, onMerge: (t) async => merged.add(t));

  setUp(() {
    merged.clear();
    fb = _MockAuth();
    guest = _MockUser();
    when(() => guest.isAnonymous).thenReturn(true);
    when(() => guest.uid).thenReturn('guest-1');
    when(() => guest.getIdToken(any())).thenAnswer((_) async => 'guest-token');
    when(() => guest.getIdToken()).thenAnswer((_) async => 'guest-token');
    when(() => fb.currentUser).thenReturn(guest);
    when(() => fb.signInWithCredential(any())).thenAnswer((_) async => _MockCred());
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_appleChannel, null);
  });

  group('state', () {
    test('no user, a guest, an account', () async {
      final s = service();
      when(() => fb.currentUser).thenReturn(null);
      expect(s.current.kind, AuthKind.none);
      when(() => fb.currentUser).thenReturn(guest);
      expect(s.current.isGuest, isTrue);
      expect(s.current.uid, 'guest-1');

      final account = _MockUser();
      when(() => account.isAnonymous).thenReturn(false);
      when(() => account.uid).thenReturn('u1');
      when(() => account.email).thenReturn('a@b.c');
      when(() => account.displayName).thenReturn('Minh');
      when(() => fb.idTokenChanges()).thenAnswer((_) => Stream.value(account));
      final st = await s.changes.first;
      expect(st.signedIn, isTrue);
      expect(st.email, 'a@b.c');
      expect(st.displayName, 'Minh');
    });

    test('ensureGuest signs in anonymously only when nobody is signed in', () async {
      when(() => fb.signInAnonymously()).thenAnswer((_) async => _MockCred());
      await service().ensureGuest();
      verifyNever(() => fb.signInAnonymously());
      when(() => fb.currentUser).thenReturn(null);
      await service().ensureGuest();
      verify(() => fb.signInAnonymously()).called(1);
    });

    test('idToken passes forceRefresh through; none without a user', () async {
      when(() => guest.getIdToken(true)).thenAnswer((_) async => 'fresh');
      expect(await service().idToken(forceRefresh: true), 'fresh');
      when(() => fb.currentUser).thenReturn(null);
      expect(await service().idToken(), isNull);
    });

    test('sign-out leaves a new guest behind', () async {
      when(() => fb.signOut()).thenAnswer((_) async {});
      when(() => fb.signInAnonymously()).thenAnswer((_) async => _MockCred());
      await service().signOut();
      verifyInOrder([() => fb.signOut(), () => fb.signInAnonymously()]);
    });

    test('supported methods: Apple only on iOS', () {
      final s = service();
      expect(s.supportsGoogle, isTrue);
      expect(s.supportsEmail, isTrue);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(s.supportsApple, isFalse);
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      expect(s.supportsApple, isTrue);
    });

    test('usesApple reads the provider list', () {
      final apple = _MockInfo();
      when(() => apple.providerId).thenReturn('apple.com');
      final google = _MockInfo();
      when(() => google.providerId).thenReturn('google.com');
      when(() => guest.providerData).thenReturn([google]);
      expect(service().usesApple, isFalse);
      when(() => guest.providerData).thenReturn([google, apple]);
      expect(service().usesApple, isTrue);
      when(() => fb.currentUser).thenReturn(null);
      expect(service().usesApple, isFalse);
    });

    test('Google client ids per platform', () {
      final ios = FirebaseAuthService.googleClientIds(TargetPlatform.iOS, server: 'web', ios: 'ios');
      expect(ios.clientId, 'ios');
      expect(ios.serverClientId, 'web');
      final android = FirebaseAuthService.googleClientIds(TargetPlatform.android, server: 'web', ios: 'ios');
      expect(android.clientId, isNull);
      final none = FirebaseAuthService.googleClientIds(TargetPlatform.iOS, server: '', ios: '');
      expect(none.clientId, isNull);
      expect(none.serverClientId, isNull);
    });
  });

  group('Google (native)', () {
    late _FakeGoogle google;
    setUp(() {
      google = _FakeGoogle();
      GoogleSignInPlatform.instance = google;
    });

    test('links the Google account to the guest and refreshes the token', () async {
      when(() => guest.linkWithCredential(any())).thenAnswer((_) async => _MockCred());
      await service().signInWithGoogle();
      final cred = verify(() => guest.linkWithCredential(captureAny())).captured.single as AuthCredential;
      expect(cred.providerId, 'google.com');
      expect(cred.token, isNull);
      verify(() => guest.getIdToken(true)).called(1);
      verifyNever(() => fb.signInWithCredential(any()));
      expect(merged, isEmpty);
    });

    test('an existing Google account: switch to it and merge the guest', () async {
      final existing = GoogleAuthProvider.credential(idToken: 'existing');
      when(() => guest.linkWithCredential(any())).thenThrow(FirebaseAuthException(code: 'credential-already-in-use', credential: existing));
      await service().signInWithGoogle();
      verify(() => fb.signInWithCredential(existing)).called(1);
      expect(merged, ['guest-token']);
    });

    test('other link errors are shown with Firebase\'s message', () async {
      when(() => guest.linkWithCredential(any())).thenThrow(FirebaseAuthException(code: 'network-request-failed', message: 'Offline.'));
      await expectLater(service().signInWithGoogle(), throwsA(isA<AuthException>().having((e) => e.message, 'message', 'Offline.')));
      when(() => guest.linkWithCredential(any())).thenThrow(FirebaseAuthException(code: 'x'));
      await expectLater(service().signInWithGoogle(), throwsA(isA<AuthException>().having((e) => e.message, 'message', 'Sign-in failed.')));
    });

    test('a signed-in account just signs in', () async {
      when(() => guest.isAnonymous).thenReturn(false);
      await service().signInWithGoogle();
      verify(() => fb.signInWithCredential(any())).called(1);
      verifyNever(() => guest.linkWithCredential(any()));
    });

    test('cancelling the picker is not an error; other picker failures are', () async {
      google.next = const GoogleSignInException(code: GoogleSignInExceptionCode.canceled);
      await service().signInWithGoogle();
      verifyNever(() => fb.signInWithCredential(any()));
      google.next = const GoogleSignInException(code: GoogleSignInExceptionCode.unknownError);
      await expectLater(service().signInWithGoogle(), throwsA(isA<AuthException>().having((e) => e.message, 'message', contains('Google sign-in failed'))));
    });
  });

  group('Google (web popup)', () {
    setUp(() => useWeb());

    test('links the Google account to the guest in a popup', () async {
      when(() => guest.linkWithPopup(any())).thenAnswer((_) async => _MockCred());
      await service().signInWithGoogle();
      final provider = verify(() => guest.linkWithPopup(captureAny())).captured.single as GoogleAuthProvider;
      expect(provider.providerId, 'google.com');
      verifyNever(() => fb.signInWithPopup(any()));
      expect(merged, isEmpty);
    });

    test('an existing Google account: switch to it and merge the guest', () async {
      final existing = GoogleAuthProvider.credential(idToken: 'existing');
      when(() => guest.linkWithPopup(any())).thenThrow(FirebaseAuthException(code: 'credential-already-in-use', credential: existing));
      await service().signInWithGoogle();
      verify(() => fb.signInWithCredential(existing)).called(1);
      expect(merged, ['guest-token']);
    });

    test('no guest token: switch without a merge', () async {
      when(() => guest.getIdToken()).thenAnswer((_) async => null);
      when(() => guest.linkWithPopup(any())).thenThrow(
        FirebaseAuthException(code: 'credential-already-in-use', credential: GoogleAuthProvider.credential(idToken: 'existing')),
      );
      await service().signInWithGoogle();
      verify(() => fb.signInWithCredential(any())).called(1);
      expect(merged, isEmpty);
    });

    test('in use without a credential, or another error, is shown', () async {
      when(() => guest.linkWithPopup(any())).thenThrow(FirebaseAuthException(code: 'credential-already-in-use', message: 'In use.'));
      await expectLater(service().signInWithGoogle(), throwsA(isA<AuthException>().having((e) => e.message, 'message', 'In use.')));
      when(() => guest.linkWithPopup(any())).thenThrow(FirebaseAuthException(code: 'network-request-failed', message: 'Offline.'));
      await expectLater(service().signInWithGoogle(), throwsA(isA<AuthException>().having((e) => e.message, 'message', 'Offline.')));
      verifyNever(() => fb.signInWithCredential(any()));
    });

    test('closing the popup is not an error', () async {
      for (final code in ['popup-closed-by-user', 'cancelled-popup-request']) {
        when(() => guest.linkWithPopup(any())).thenThrow(FirebaseAuthException(code: code));
        await service().signInWithGoogle();
      }
      verifyNever(() => fb.signInWithCredential(any()));
    });

    test('a signed-in account, or nobody, signs in with the popup', () async {
      when(() => fb.signInWithPopup(any())).thenAnswer((_) async => _MockCred());
      when(() => guest.isAnonymous).thenReturn(false);
      await service().signInWithGoogle();
      when(() => fb.currentUser).thenReturn(null);
      await service().signInWithGoogle();
      verify(() => fb.signInWithPopup(any())).called(2);
      verifyNever(() => guest.linkWithPopup(any()));
    });
  });

  test('without an auth given it uses the app\'s Firebase Auth', () async {
    setupFirebaseCoreMocks();
    await Firebase.initializeApp();
    expect(FirebaseAuthService().runtimeType, FirebaseAuthService);
  });

  group('Apple', () {
    test('links the Apple credential (identity token + authorization code)', () async {
      final requests = <Object?>[];
      _apple(binding, code: 'auth-code', requests: requests);
      when(() => guest.linkWithCredential(any())).thenAnswer((_) async => _MockCred());
      await service().signInWithApple();
      final cred = verify(() => guest.linkWithCredential(captureAny())).captured.single as OAuthCredential;
      expect(cred.providerId, 'apple.com');
      expect(cred.idToken, 'apple-id-token');
      expect(cred.accessToken, 'auth-code');
      expect('${requests.single}', contains('email'));
    });

    test('an Apple account already in use: switch and merge (email-already-in-use too)', () async {
      _apple(binding, code: 'c');
      when(() => guest.linkWithCredential(any())).thenThrow(FirebaseAuthException(code: 'email-already-in-use'));
      await service().signInWithApple();
      // No credential in the error: sign in with the one we have.
      final used = verify(() => fb.signInWithCredential(captureAny())).captured.single as OAuthCredential;
      expect(used.providerId, 'apple.com');
      expect(merged, ['guest-token']);
    });

    test('no guest token: switch without a merge', () async {
      _apple(binding, code: 'c');
      when(() => guest.getIdToken()).thenAnswer((_) async => null);
      when(() => guest.linkWithCredential(any())).thenThrow(FirebaseAuthException(code: 'credential-already-in-use'));
      await service().signInWithApple();
      expect(merged, isEmpty);
    });

    test('cancel is silent; a failure is an AuthException', () async {
      _apple(binding, error: 'authorization-error/canceled');
      await service().signInWithApple();
      _apple(binding, error: 'authorization-error/failed');
      await expectLater(service().signInWithApple(), throwsA(isA<AuthException>()));
    });

    test('a fresh authorization code for account deletion: iOS only, no scopes', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await expectLater(service().appleAuthorizationCode(), throwsA(isA<AuthException>().having((e) => e.message, 'message', contains('iPhone'))));

      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final requests = <Object?>[];
      _apple(binding, code: 'delete-code', requests: requests);
      expect(await service().appleAuthorizationCode(), 'delete-code');
      expect('${requests.single}', isNot(contains('email')));

      _apple(binding, error: 'authorization-error/canceled');
      expect(await service().appleAuthorizationCode(), isNull);
      _apple(binding, error: 'authorization-error/unknown');
      await expectLater(service().appleAuthorizationCode(), throwsA(isA<AuthException>()));
    });
  });

  group('email code', () {
    test('start posts the address; errors carry the server message, rate limits a fixed one', () async {
      final server = FakeServer({
        'POST /v1/auth/email/start': (RequestOptions o) => switch ((o.data as Map)['email']) {
          'slow@x.y' => (429, null),
          'bad@x.y' => (400, apiError('bad_email', 'That email address looks wrong.')),
          'odd@x.y' => (500, 'oops'),
          _ => (204, null),
        },
      });
      final s = service(dio: Dio()..httpClientAdapter = server);
      await s.startEmail('a@b.c');
      expect(server.last.data, {'email': 'a@b.c'});
      await expectLater(s.startEmail('slow@x.y'), throwsA(isA<AuthException>().having((e) => e.message, 'm', contains('Too many tries'))));
      await expectLater(s.startEmail('bad@x.y'), throwsA(isA<AuthException>().having((e) => e.message, 'm', 'That email address looks wrong.')));
      await expectLater(s.startEmail('odd@x.y'), throwsA(isA<AuthException>().having((e) => e.message, 'm', 'Could not send the code. Please try again.')));
    });

    test('verify signs in with the custom token and merges the guest into another account', () async {
      final server = FakeServer({
        'POST /v1/auth/email/verify': (200, {'custom_token': 'ct'}),
      });
      final account = _MockUser();
      when(() => account.uid).thenReturn('u1');
      when(() => fb.signInWithCustomToken('ct')).thenAnswer((_) async {
        when(() => fb.currentUser).thenReturn(account);
        return _MockCred();
      });
      await service(dio: Dio()..httpClientAdapter = server).verifyEmail('a@b.c', '123456');
      expect(server.last.data, {'email': 'a@b.c', 'code': '123456'});
      expect(merged, ['guest-token']);
    });

    test('verify: the same uid (a guest upgraded in place) is not merged; a non-guest has nothing to merge', () async {
      final server = FakeServer({
        'POST /v1/auth/email/verify': (200, {'custom_token': 'ct'}),
      });
      when(() => fb.signInWithCustomToken('ct')).thenAnswer((_) async => _MockCred());
      await service(dio: Dio()..httpClientAdapter = server).verifyEmail('a@b.c', '1');
      expect(merged, isEmpty);
      clearInteractions(guest);
      when(() => guest.isAnonymous).thenReturn(false);
      await service(dio: Dio()..httpClientAdapter = server).verifyEmail('a@b.c', '1');
      expect(merged, isEmpty);
      verifyNever(() => guest.getIdToken());
    });

    test('a wrong code is an AuthException and nothing is signed in', () async {
      final server = FakeServer({'POST /v1/auth/email/verify': (400, apiError('bad_code'))});
      await expectLater(
        service(dio: Dio()..httpClientAdapter = server).verifyEmail('a@b.c', '0'),
        throwsA(isA<AuthException>().having((e) => e.message, 'm', 'That code is wrong or has expired.')),
      );
      verifyNever(() => fb.signInWithCustomToken(any()));
    });
  });
}
