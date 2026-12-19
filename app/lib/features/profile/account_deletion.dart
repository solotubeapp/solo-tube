import '../../auth/auth_service.dart';
import '../../data/repository.dart';

/// The learner closed the Sign in with Apple sheet: nothing was sent or deleted.
class AppleConfirmCancelled implements Exception {
  const AppleConfirmCancelled();
}

/// One "Delete account" sheet: DELETE /v1/me, with a fresh Sign in with Apple
/// authorization code when the account uses Apple (guideline 5.1.1(v)).
///
/// [run] is the sheet's action, and is called again for every "Try again". It throws
/// on any failure (the learner stays signed in) and returns only after the server
/// answered 204. Between attempts it remembers whether Apple must be asked again:
/// each code works once, and the server remembers a revocation that already
/// succeeded, so a retry after a later step failed goes without one.
class AccountDeletion {
  AccountDeletion(this._repo, this._auth) : _askApple = _auth.usesApple;

  final SoloRepository _repo;
  final AuthService _auth;

  /// Ask Apple for a code before the next request.
  bool _askApple;

  Future<void> run() async {
    final code = _askApple ? await _appleCode() : null;
    try {
      await _delete(code);
    } on AccountDeletionException catch (e) {
      // The server knows the account uses Apple (e.g. linked on another device).
      if (e.failure != AccountDeletionFailure.appleReauthRequired || code != null) rethrow;
      await _delete(await _appleCode());
    }
  }

  Future<String> _appleCode() async {
    final code = await _auth.appleAuthorizationCode();
    if (code == null || code.isEmpty) throw const AppleConfirmCancelled();
    return code;
  }

  Future<void> _delete(String? code) async {
    try {
      await _repo.deleteAccount(appleAuthorizationCode: code);
    } on AccountDeletionException catch (e) {
      _askApple = switch (e.failure) {
        // Nothing deleted; the code is spent or unusable: ask Apple again.
        AccountDeletionFailure.appleReauthRequired || AccountDeletionFailure.appleCodeInvalid || AccountDeletionFailure.appleRevokeFailed => true,
        // Apple is done (or not needed): the retry goes without a code.
        AccountDeletionFailure.deleteFailed || AccountDeletionFailure.signInDeleteFailed => false,
      };
      rethrow;
    } catch (_) {
      // Network: a code sent may have been used. Retry without one; a 409 asks Apple again.
      _askApple = false;
      rethrow;
    }
  }

  /// What the sheet says after [run] failed.
  static String errorText(Object e) => switch (e) {
    AppleConfirmCancelled() => 'Deleting an account that uses Sign in with Apple needs a quick confirmation with Apple. Tap Try again when you’re ready.',
    AuthException(:final message) => message,
    AccountDeletionException(failure: AccountDeletionFailure.appleCodeInvalid) =>
      'The confirmation with Apple expired. Tap Try again to confirm with Apple again.',
    AccountDeletionException(failure: AccountDeletionFailure.appleReauthRequired) => 'Please confirm with Apple again to delete your account.',
    AccountDeletionException(failure: AccountDeletionFailure.appleRevokeFailed) =>
      'Couldn’t reach Apple to finish deleting your account. Try again in a moment.',
    AccountDeletionException(failure: AccountDeletionFailure.signInDeleteFailed) =>
      'Your data was deleted, but removing your sign-in didn’t finish. Tap Try again to complete it.',
    _ => 'Couldn’t delete your account. Check your connection and try again.',
  };
}
