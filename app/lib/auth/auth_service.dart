import 'dart:async';

/// Who the learner is. Everyone starts as a guest (anonymous account); signing in
/// links Google / Apple / email to the same account so nothing is lost.
enum AuthKind { none, guest, account }

class AuthState {
  const AuthState(this.kind, {this.uid, this.email, this.displayName});
  final AuthKind kind;
  final String? uid, email, displayName;

  bool get isGuest => kind == AuthKind.guest;
  bool get signedIn => kind == AuthKind.account;
}

class AuthException implements Exception {
  const AuthException(this.message);
  final String message;
  @override
  String toString() => message;
}

abstract interface class AuthService {
  Stream<AuthState> get changes;
  AuthState get current;

  /// Ensures there is at least a guest identity.
  Future<void> ensureGuest();
  Future<String?> idToken({bool forceRefresh = false});

  bool get supportsApple;
  bool get supportsGoogle;
  bool get supportsEmail;

  Future<void> signInWithGoogle();
  Future<void> signInWithApple();

  /// Whether the signed-in account uses Sign in with Apple: deleting it needs a fresh
  /// Apple authorization so the server can revoke the Apple tokens (guideline 5.1.1(v)).
  bool get usesApple;

  /// Runs Sign in with Apple again, without changing who is signed in, for a fresh
  /// one-time authorization code. Null when the learner cancels; [AuthException] when
  /// it fails or this device cannot sign in with Apple.
  Future<String?> appleAuthorizationCode();

  /// Email one-time code: the backend mails it and returns a custom token on verify.
  Future<void> startEmail(String email);
  Future<void> verifyEmail(String email, String code);

  Future<void> signOut();
}
