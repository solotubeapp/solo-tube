import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'system_notifications.dart';
import '../../core/platform/app_platform.dart';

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

  /// Data of messages that arrive while the app is open (on Android they are also
  /// shown as a system notification, like in the background).
  Stream<Map<String, String>> get foreground;

  /// Data of notifications the learner tapped while the app was running in the background.
  Stream<Map<String, String>> get opened;

  /// Data of the notification whose tap launched the app, if any.
  Future<Map<String, String>?> initialMessage();

  /// Opens the app's notification settings (the way back once the system stops
  /// asking). False when there is no such screen here.
  Future<bool> openSettings();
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
  @override
  Future<bool> openSettings() async => false;
}

/// Firebase Cloud Messaging (APNs on iOS through Firebase).
class FirebasePushMessaging implements PushMessaging {
  FirebasePushMessaging([FirebaseMessaging? m, SystemNotifications? system]) : _m = m ?? FirebaseMessaging.instance, _system = system ?? SystemNotifications();
  final FirebaseMessaging _m;
  final SystemNotifications _system;

  static Map<String, String> _data(RemoteMessage m) => {for (final e in m.data.entries) e.key: '${e.value}'};

  @override
  bool get supported => !AppPlatform.isWeb;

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
    // iOS: shown while the app is open too (Android: see [foreground]).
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
  Stream<Map<String, String>> get foreground => FirebaseMessaging.onMessage.map((m) {
    // FCM doesn't display notification messages while an Android app is open; show it
    // the same way a background push looks (no-op on iOS, which presents it itself).
    final n = m.notification;
    if (n != null) unawaited(_system.show(title: n.title, body: n.body, route: foregroundRoute(_data(m))));
    return _data(m);
  });

  /// Where the shown notification leads when tapped (checked again by routeFromPush).
  @visibleForTesting
  static String? foregroundRoute(Map<String, String> data) {
    final r = data['route'];
    if (r != null && r.startsWith('/')) return r;
    final v = data['video_id'];
    return v == null || v.isEmpty ? null : '/watch/$v';
  }

  @override
  Stream<Map<String, String>> get opened {
    // Taps on FCM's own notifications and on the ones shown above.
    final out = StreamController<Map<String, String>>();
    final subs = <StreamSubscription<Object?>>[];
    out
      ..onListen = () {
        subs
          ..add(FirebaseMessaging.onMessageOpenedApp.map(_data).listen(out.add))
          ..add(_system.opened.listen((route) => out.add({'route': route})));
      }
      ..onCancel = () async {
        for (final s in subs) {
          await s.cancel();
        }
      };
    return out.stream;
  }

  @override
  Future<Map<String, String>?> initialMessage() async {
    final m = await _m.getInitialMessage();
    if (m != null) return _data(m);
    final route = await _system.takeLaunchRoute();
    return route == null ? null : {'route': route};
  }

  @override
  Future<bool> openSettings() => _system.openSettings();
}

/// Overridden in main() with [FirebasePushMessaging] on mobile builds with Firebase.
final pushMessagingProvider = Provider<PushMessaging>((ref) => const NoPushMessaging());
