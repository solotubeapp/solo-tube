import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The device's push channel (FCM / APNs), behind an interface so the rest of the app
/// and the tests never touch the plugin.
abstract interface class PushMessaging {
  /// Real push exists on this build (mobile app with Firebase). False on the web preview.
  bool get supported;
  Future<bool> hasPermission();

  /// Shows the system prompt (iOS / Android 13+). True when alerts are allowed.
  Future<bool> requestPermission();
  Future<String?> token();
  Stream<String> get tokenRefresh;

  /// Data of messages that arrive while the app is open.
  Stream<Map<String, String>> get foreground;

  /// Data of notifications the learner tapped while the app was running in the background.
  Stream<Map<String, String>> get opened;

  /// Data of the notification whose tap launched the app, if any.
  Future<Map<String, String>?> initialMessage();
}

/// No push (web preview, tests, builds without Firebase).
class NoPushMessaging implements PushMessaging {
  const NoPushMessaging();
  @override
  bool get supported => false;
  @override
  Future<bool> hasPermission() async => false;
  @override
  Future<bool> requestPermission() async => false;
  @override
  Future<String?> token() async => null;
  @override
  Stream<String> get tokenRefresh => const Stream.empty();
  @override
  Stream<Map<String, String>> get foreground => const Stream.empty();
  @override
  Stream<Map<String, String>> get opened => const Stream.empty();
  @override
  Future<Map<String, String>?> initialMessage() async => null;
}

/// Firebase Cloud Messaging (APNs on iOS through Firebase).
class FirebasePushMessaging implements PushMessaging {
  FirebasePushMessaging([FirebaseMessaging? m]) : _m = m ?? FirebaseMessaging.instance;
  final FirebaseMessaging _m;

  static Map<String, String> _data(RemoteMessage m) => {for (final e in m.data.entries) e.key: '${e.value}'};

  @override
  bool get supported => !kIsWeb;

  bool _allowed(NotificationSettings s) =>
      s.authorizationStatus == AuthorizationStatus.authorized || s.authorizationStatus == AuthorizationStatus.provisional;

  @override
  Future<bool> hasPermission() async {
    final ok = _allowed(await _m.getNotificationSettings());
    if (ok) await _m.setForegroundNotificationPresentationOptions(alert: true, badge: true, sound: true);
    return ok;
  }

  @override
  Future<bool> requestPermission() async {
    final s = await _m.requestPermission(alert: true, badge: true, sound: true);
    // Shown while the app is open too (the in-app badge also updates).
    await _m.setForegroundNotificationPresentationOptions(alert: true, badge: true, sound: true);
    return _allowed(s);
  }

  @override
  Future<String?> token() async {
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      // FCM needs the APNs token first; it can take a moment after permission.
      for (var i = 0; i < 5 && await _m.getAPNSToken() == null; i++) {
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    }
    // The token API stays the target the Go Admin SDK sends to; registration by
    // installation ID is opt-in and not enabled in this app.
    // ignore: deprecated_member_use
    return _m.getToken();
  }

  @override
  // ignore: deprecated_member_use
  Stream<String> get tokenRefresh => _m.onTokenRefresh;

  @override
  Stream<Map<String, String>> get foreground => FirebaseMessaging.onMessage.map(_data);

  @override
  Stream<Map<String, String>> get opened => FirebaseMessaging.onMessageOpenedApp.map(_data);

  @override
  Future<Map<String, String>?> initialMessage() async {
    final m = await _m.getInitialMessage();
    return m == null ? null : _data(m);
  }
}

/// Overridden in main() with [FirebasePushMessaging] on mobile builds with Firebase.
final pushMessagingProvider = Provider<PushMessaging>((ref) => const NoPushMessaging());
