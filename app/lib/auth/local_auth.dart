import 'dart:async';

import 'package:uuid/uuid.dart';

import '../core/config.dart';
import '../data/local_store.dart';
import 'auth_service.dart';

/// Guest-only identity kept on the device. Used by the web preview (no backend)
/// and against a dev backend started with AUTH_DEV_BYPASS (token `dev:<id>`).
class LocalAuthService implements AuthService {
  LocalAuthService(this._local);
  final LocalStore _local;
  final _ctrl = StreamController<AuthState>.broadcast();

  @override
  Stream<AuthState> get changes => _ctrl.stream;

  @override
  AuthState get current => _local.guestId == null ? const AuthState(AuthKind.none) : AuthState(AuthKind.guest, uid: _local.guestId);

  @override
  Future<void> ensureGuest() async {
    if (_local.guestId != null) return;
    await _local.setGuestId('anon-${const Uuid().v4()}');
    _ctrl.add(current);
  }

  @override
  Future<String?> idToken({bool forceRefresh = false}) async => _local.guestId == null ? null : 'dev:${_local.guestId}';

  @override
  bool get supportsApple => AppConfig.signInPreview;
  @override
  bool get supportsGoogle => AppConfig.signInPreview;
  @override
  bool get supportsEmail => AppConfig.signInPreview;

  static const _msg = 'Sign-in is not available in this preview. You can keep using Solo Tube as a guest.';

  @override
  Future<void> signInWithGoogle() async => throw const AuthException(_msg);
  @override
  Future<void> signInWithApple() async => throw const AuthException(_msg);
  @override
  bool get usesApple => false; // guest only
  @override
  Future<String?> appleAuthorizationCode() async => throw const AuthException(_msg);
  @override
  Future<void> startEmail(String email) async => throw const AuthException(_msg);
  @override
  Future<void> verifyEmail(String email, String code) async => throw const AuthException(_msg);

  @override
  Future<void> signOut() async {}
}
