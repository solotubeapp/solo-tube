// Firebase client config per platform (Firebase project solotube-app). Client API keys
// and app ids are public identifiers, not secrets; access is enforced by Firebase Auth
// and the backend.
//
// Two ways to configure a native build (app/README.md, "Firebase"):
//  1. --dart-define values (CI, no files in the repo):
//       FIREBASE_PROJECT_ID, FIREBASE_MESSAGING_SENDER_ID, FIREBASE_STORAGE_BUCKET,
//       FIREBASE_ANDROID_APP_ID + FIREBASE_API_KEY_ANDROID (Android),
//       FIREBASE_IOS_APP_ID + FIREBASE_API_KEY_IOS + IOS_BUNDLE_ID (+ GOOGLE_IOS_CLIENT_ID) (iOS).
//  2. The console's files: android/app/google-services.json (the Gradle plugin turns it
//     into resources) or ios/Runner/GoogleService-Info.plist (in the Runner target).
//     [currentPlatform] is then null and Firebase.initializeApp() reads them natively.
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'core/platform/app_platform.dart';

abstract final class DefaultFirebaseOptions {
  static const projectId = String.fromEnvironment('FIREBASE_PROJECT_ID', defaultValue: 'solotube-app');
  static const messagingSenderId = String.fromEnvironment('FIREBASE_MESSAGING_SENDER_ID');
  static const storageBucket = String.fromEnvironment('FIREBASE_STORAGE_BUCKET');

  static const androidAppId = String.fromEnvironment('FIREBASE_ANDROID_APP_ID');
  static const androidApiKey = String.fromEnvironment('FIREBASE_API_KEY_ANDROID');
  static const iosAppId = String.fromEnvironment('FIREBASE_IOS_APP_ID');
  static const iosApiKey = String.fromEnvironment('FIREBASE_API_KEY_IOS');
  static const iosBundleId = String.fromEnvironment('IOS_BUNDLE_ID');

  /// The iOS OAuth client (GoogleService-Info.plist CLIENT_ID), for Google sign-in.
  static const iosClientId = String.fromEnvironment('GOOGLE_IOS_CLIENT_ID');

  /// The *web* OAuth client id of the Firebase project (Google Cloud console > Credentials,
  /// "Web client (auto created by Google Service)"). Google sign-in on Android needs it to
  /// get an ID token Firebase accepts; google-services.json carries it as
  /// default_web_client_id, which is used when this is empty.
  static const googleServerClientId = String.fromEnvironment('GOOGLE_SERVER_CLIENT_ID');

  /// The options from --dart-define for this platform, or null: then the native config
  /// files are used if the build has them (see [FirebaseSetup.initialize]).
  static FirebaseOptions? get currentPlatform => forPlatform(AppPlatform.isWeb ? null : defaultTargetPlatform);

  @visibleForTesting
  static FirebaseOptions? forPlatform(TargetPlatform? platform) => switch (platform) {
    null => web,
    TargetPlatform.android => android,
    TargetPlatform.iOS => ios,
    _ => null,
  };

  static const FirebaseOptions? web = null;

  static FirebaseOptions? get android => build(appId: androidAppId, apiKey: androidApiKey);

  static FirebaseOptions? get ios => build(appId: iosAppId, apiKey: iosApiKey, iosBundleId: iosBundleId, iosClientId: iosClientId);

  /// Options from the given values; null unless the app id, API key and sender id are
  /// all set (a half-configured build falls back to the native files).
  @visibleForTesting
  static FirebaseOptions? build({
    required String appId,
    required String apiKey,
    String senderId = messagingSenderId,
    String project = projectId,
    String bucket = storageBucket,
    String iosBundleId = '',
    String iosClientId = '',
  }) {
    if (appId.isEmpty || apiKey.isEmpty || senderId.isEmpty || project.isEmpty) return null;
    return FirebaseOptions(
      apiKey: apiKey,
      appId: appId,
      messagingSenderId: senderId,
      projectId: project,
      storageBucket: bucket.isEmpty ? null : bucket,
      iosBundleId: iosBundleId.isEmpty ? null : iosBundleId,
      iosClientId: iosClientId.isEmpty ? null : iosClientId,
    );
  }
}

/// Starts Firebase for an API build.
abstract final class FirebaseSetup {
  /// True when Firebase started: from --dart-define options, or else from the native
  /// config files (google-services.json / GoogleService-Info.plist). False when the build
  /// has neither: debug builds then run as a dev guest, release builds stop (main.dart).
  static Future<bool> initialize({FirebaseOptions? options, Future<FirebaseApp> Function({FirebaseOptions? options})? init}) async {
    final start = init ?? ({FirebaseOptions? options}) => Firebase.initializeApp(options: options);
    final opts = options ?? DefaultFirebaseOptions.currentPlatform;
    // The web has no native config: without options there is nothing to try.
    if (opts == null && AppPlatform.isWeb) return false;
    try {
      await start(options: opts);
      return true;
    } catch (e) {
      debugPrint('Firebase is not configured for this build: $e');
      return false;
    }
  }

  static const notConfiguredMessage =
      'This build has no Firebase configuration, so sign-in and notifications cannot work.\n\n'
      'Add android/app/google-services.json or ios/Runner/GoogleService-Info.plist, or pass the '
      'FIREBASE_* --dart-define values (app/README.md, "Firebase").';
}
