// Firebase client config per platform. Generated from the Firebase project
// (solotube-app). Client API keys are public identifiers, not secrets; access is
// enforced by Firebase Auth and the backend.
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

abstract final class DefaultFirebaseOptions {
  /// Null when the platform is not registered yet (the app then runs in guest mode).
  static FirebaseOptions? get currentPlatform {
    if (kIsWeb) return web;
    return null;
  }

  static const FirebaseOptions? web = null;
}
