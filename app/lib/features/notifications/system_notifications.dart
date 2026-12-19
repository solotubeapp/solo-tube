import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../core/platform/app_platform.dart';

/// The app's own bridge to the system's notifications (android MainActivity.kt):
/// shows a push that arrived while the app is open (FCM only displays background
/// ones on Android), reports taps on those, and opens the app's notification settings.
class SystemNotifications {
  SystemNotifications({MethodChannel? channel, TargetPlatform? platform, Future<bool> Function(Uri)? launch})
    : _ch = channel ?? const MethodChannel('solotube/notifications'),
      _platform = platform ?? defaultTargetPlatform,
      _launch = launch ?? launchUrl {
    if (_android) _ch.setMethodCallHandler(_onCall);
  }

  final MethodChannel _ch;
  final TargetPlatform _platform;
  final Future<bool> Function(Uri) _launch;
  final _opened = StreamController<String>.broadcast();

  bool get _android => !AppPlatform.isWeb && _platform == TargetPlatform.android;

  Future<Object?> _onCall(MethodCall call) async {
    if (call.method == 'opened' && call.arguments is String) _opened.add(call.arguments as String);
    return null;
  }

  /// Routes of shown notifications the learner tapped while the app was running.
  Stream<String> get opened => _opened.stream;

  /// Android: shows a push received in the foreground on the new-videos channel (no-op
  /// without notification permission). iOS presents foreground pushes itself.
  Future<void> show({String? title, String? body, String? route}) async {
    if (!_android || ((title ?? '').isEmpty && (body ?? '').isEmpty)) return;
    try {
      await _ch.invokeMethod<void>('show', {'title': title, 'body': body, 'route': route});
    } on PlatformException catch (e) {
      debugPrint('notification: $e');
    } on MissingPluginException {
      // Not the app's activity (tests, add-to-app).
    }
  }

  /// The route of the shown notification whose tap launched the app, once.
  Future<String?> takeLaunchRoute() async {
    if (!_android) return null;
    try {
      return await _ch.invokeMethod<String>('takeLaunchRoute');
    } on MissingPluginException {
      return null;
    }
  }

  /// Opens this app's notification settings, for a permission the system no longer
  /// asks for (Android 13+ after two refusals, iOS after one). False if it couldn't.
  Future<bool> openSettings() async {
    if (AppPlatform.isWeb) return false;
    try {
      if (_android) return await _ch.invokeMethod<bool>('openSettings') ?? false;
      if (_platform == TargetPlatform.iOS) return await _launch(Uri.parse('app-settings:'));
    } on PlatformException catch (e) {
      debugPrint('notification settings: $e');
    } on MissingPluginException {
      // See show().
    }
    return false;
  }
}
