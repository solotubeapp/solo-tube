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

  /// Email one-time code: the backend mails it and returns a custom token on verify.
  Future<void> startEmail(String email);
  Future<void> verifyEmail(String email, String code);

  Future<void> signOut();
}
