import 'dart:async';

import 'package:dio/dio.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';

import '../core/config.dart';
import '../firebase_options.dart';
import 'auth_service.dart';
import '../core/platform/app_platform.dart';

/// Firebase Auth: anonymous guest first, then Google / Apple / email linked to the
/// same uid. When the provider account already exists, we switch to it and ask the
/// backend to merge the guest's history into it.
class FirebaseAuthService implements AuthService {
  FirebaseAuthService({FirebaseAuth? auth, Dio? dio, this.onMerge})
    : _auth = auth ?? FirebaseAuth.instance,
      _dio = dio ?? Dio(BaseOptions(baseUrl: AppConfig.apiBase, contentType: 'application/json'));

  final FirebaseAuth _auth;
  final Dio _dio;

  /// Called with the old guest token after switching to an existing account.
  final Future<void> Function(String guestToken)? onMerge;

  // google_sign_in 7 must be initialized once per app run; a failed attempt may retry.
  static Future<void>? _googleInit;

  Future<void> _initGoogle(GoogleSignIn gs) {
    final ids = googleClientIds(defaultTargetPlatform);
    return _googleInit ??= gs.initialize(clientId: ids.clientId, serverClientId: ids.serverClientId).catchError((Object e) {
      _googleInit = null;
      throw e;
    });
  }

  /// The OAuth clients for google_sign_in. Android needs the project's *web* client as
  /// serverClientId to get an ID token Firebase accepts (GOOGLE_SERVER_CLIENT_ID, else
  /// google-services.json's default_web_client_id is used natively). iOS takes its own
  /// client (GOOGLE_IOS_CLIENT_ID, else GoogleService-Info.plist / Info.plist GIDClientID).
  @visibleForTesting
  static ({String? clientId, String? serverClientId}) googleClientIds(
    TargetPlatform platform, {
    String server = DefaultFirebaseOptions.googleServerClientId,
    String ios = DefaultFirebaseOptions.iosClientId,
  }) => (clientId: platform == TargetPlatform.iOS && ios.isNotEmpty ? ios : null, serverClientId: server.isEmpty ? null : server);

  @override
  Stream<AuthState> get changes => _auth.idTokenChanges().map(_map);

  @override
  AuthState get current => _map(_auth.currentUser);

  AuthState _map(User? u) {
    if (u == null) return const AuthState(AuthKind.none);
    return AuthState(u.isAnonymous ? AuthKind.guest : AuthKind.account, uid: u.uid, email: u.email, displayName: u.displayName);
  }

  @override
  Future<void> ensureGuest() async {
    if (_auth.currentUser == null) await _auth.signInAnonymously();
  }

  @override
  Future<String?> idToken({bool forceRefresh = false}) async => _auth.currentUser?.getIdToken(forceRefresh);

  @override
  bool get supportsApple => !AppPlatform.isWeb && defaultTargetPlatform == TargetPlatform.iOS;
  @override
  bool get supportsGoogle => true;
  @override
  bool get supportsEmail => true;

  /// Links the credential to the current guest, or signs in to the existing
  /// account and merges the guest into it.
  Future<void> _linkOrSignIn(AuthCredential cred) async {
    final user = _auth.currentUser;
    if (user != null && user.isAnonymous) {
      try {
        await user.linkWithCredential(cred);
        await user.getIdToken(true);
        return;
      } on FirebaseAuthException catch (e) {
        if (e.code != 'credential-already-in-use' && e.code != 'email-already-in-use') rethrow;
        final guestToken = await user.getIdToken();
        await _auth.signInWithCredential(e.credential ?? cred);
        if (guestToken != null) await onMerge?.call(guestToken);
        return;
      }
    }
    await _auth.signInWithCredential(cred);
  }

  @override
  Future<void> signInWithGoogle() async {
    try {
      if (AppPlatform.isWeb) {
        final provider = GoogleAuthProvider();
        final user = _auth.currentUser;
        if (user != null && user.isAnonymous) {
          try {
            await user.linkWithPopup(provider);
            return;
          } on FirebaseAuthException catch (e) {
            if (e.code != 'credential-already-in-use' || e.credential == null) rethrow;
            final guestToken = await user.getIdToken();
            await _auth.signInWithCredential(e.credential!);
            if (guestToken != null) await onMerge?.call(guestToken);
            return;
          }
        }
        await _auth.signInWithPopup(provider);
        return;
      }
      final gs = GoogleSignIn.instance;
      await _initGoogle(gs);
      final account = await gs.authenticate();
      final idToken = account.authentication.idToken;
      await _linkOrSignIn(GoogleAuthProvider.credential(idToken: idToken));
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled) return;
      throw AuthException('Google sign-in failed. Please try again.');
    } on FirebaseAuthException catch (e) {
      if (e.code == 'popup-closed-by-user' || e.code == 'cancelled-popup-request') return;
      throw AuthException(e.message ?? 'Sign-in failed.');
    }
  }

  @override
  Future<void> signInWithApple() async {
    try {
      final apple = await SignInWithApple.getAppleIDCredential(scopes: [AppleIDAuthorizationScopes.email, AppleIDAuthorizationScopes.fullName]);
      final cred = OAuthProvider('apple.com').credential(idToken: apple.identityToken, accessToken: apple.authorizationCode);
      await _linkOrSignIn(cred);
    } on SignInWithAppleAuthorizationException catch (e) {
      if (e.code == AuthorizationErrorCode.canceled) return;
      throw const AuthException('Apple sign-in failed. Please try again.');
    }
  }

  @override
  bool get usesApple => _auth.currentUser?.providerData.any((p) => p.providerId == 'apple.com') ?? false;

  @override
  Future<String?> appleAuthorizationCode() async {
    if (!supportsApple) {
      throw const AuthException('This account uses Sign in with Apple. To delete it, open Solo Tube on your iPhone or iPad.');
    }
    try {
      // No scopes: only the authorization code is needed, and Apple shares no new data.
      final apple = await SignInWithApple.getAppleIDCredential(scopes: const []);
      return apple.authorizationCode;
    } on SignInWithAppleAuthorizationException catch (e) {
      if (e.code == AuthorizationErrorCode.canceled) return null;
      throw const AuthException('Apple sign-in failed. Please try again.');
    }
  }

  @override
  Future<void> startEmail(String email) async {
    try {
      await _dio.post('/v1/auth/email/start', data: {'email': email});
    } on DioException catch (e) {
      throw AuthException(_apiMessage(e, 'Could not send the code. Please try again.'));
    }
  }

  @override
  Future<void> verifyEmail(String email, String code) async {
    final String token;
    try {
      final r = await _dio.post<Map<String, dynamic>>('/v1/auth/email/verify', data: {'email': email, 'code': code});
      token = r.data!['custom_token'] as String;
    } on DioException catch (e) {
      throw AuthException(_apiMessage(e, 'That code is wrong or has expired.'));
    }
    final guest = _auth.currentUser;
    final guestToken = guest != null && guest.isAnonymous ? await guest.getIdToken() : null;
    await _auth.signInWithCustomToken(token);
    if (guestToken != null && guest!.uid != _auth.currentUser?.uid) await onMerge?.call(guestToken);
  }

  String _apiMessage(DioException e, String fallback) {
    final data = e.response?.data;
    if (e.response?.statusCode == 429) return 'Too many tries. Please wait a few minutes.';
    if (data is Map && data['error'] is Map) return (data['error'] as Map)['message'] as String? ?? fallback;
    return fallback;
  }

  @override
  Future<void> signOut() async {
    await _auth.signOut();
    await _auth.signInAnonymously();
  }
}
