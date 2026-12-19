// The app registers with FCM's token API on purpose (push_messaging.dart).
// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:firebase_messaging_platform_interface/firebase_messaging_platform_interface.dart' show FirebaseMessagingPlatform;
import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:solo_tube/features/notifications/push_messaging.dart';
import 'package:solo_tube/features/notifications/system_notifications.dart';

class _MockMessaging extends Mock implements FirebaseMessaging {}

/// The app's notification bridge without the platform channel.
class _FakeSystem extends SystemNotifications {
  _FakeSystem() : super(platform: TargetPlatform.iOS);
  final shown = <(String?, String?, String?)>[];
  final taps = StreamController<String>.broadcast();
  String? launchRoute;
  bool settingsOpened = false;

  @override
  Future<void> show({String? title, String? body, String? route}) async => shown.add((title, body, route));
  @override
  Stream<String> get opened => taps.stream;
  @override
  Future<String?> takeLaunchRoute() async => launchRoute;
  @override
  Future<bool> openSettings() async => settingsOpened = true;
}

NotificationSettings _settings(AuthorizationStatus s) => NotificationSettings(
  alert: AppleNotificationSetting.enabled,
  announcement: AppleNotificationSetting.disabled,
  authorizationStatus: s,
  badge: AppleNotificationSetting.enabled,
  carPlay: AppleNotificationSetting.disabled,
  lockScreen: AppleNotificationSetting.enabled,
  notificationCenter: AppleNotificationSetting.enabled,
  showPreviews: AppleShowPreviewSetting.always,
  timeSensitive: AppleNotificationSetting.disabled,
  criticalAlert: AppleNotificationSetting.disabled,
  sound: AppleNotificationSetting.enabled,
  providesAppNotificationSettings: AppleNotificationSetting.disabled,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _MockMessaging m;
  late _FakeSystem system;
  late FirebasePushMessaging push;

  setUp(() {
    m = _MockMessaging();
    system = _FakeSystem();
    push = FirebasePushMessaging(m, system);
    when(
      () => m.setForegroundNotificationPresentationOptions(alert: any(named: 'alert'), badge: any(named: 'badge'), sound: any(named: 'sound')),
    ).thenAnswer((_) async {});
  });
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('NoPushMessaging does nothing and allows nothing', () async {
    const n = NoPushMessaging();
    expect(n.supported, isFalse);
    expect(await n.hasPermission(), isFalse);
    expect(await n.requestPermission(), isFalse);
    expect(await n.token(), isNull);
    expect(await n.tokenRefresh.isEmpty, isTrue);
    expect(await n.foreground.isEmpty, isTrue);
    expect(await n.opened.isEmpty, isTrue);
    expect(await n.initialMessage(), isNull);
    expect(await n.openSettings(), isFalse);
  });

  group('permission', () {
    test('authorized and provisional count as allowed; foreground alerts are turned on', () async {
      expect(push.supported, isTrue);
      for (final (s, ok) in [
        (AuthorizationStatus.authorized, true),
        (AuthorizationStatus.provisional, true),
        (AuthorizationStatus.denied, false),
        (AuthorizationStatus.notDetermined, false),
      ]) {
        when(() => m.getNotificationSettings()).thenAnswer((_) async => _settings(s));
        expect(await push.hasPermission(), ok, reason: '$s');
      }
      verify(() => m.setForegroundNotificationPresentationOptions(alert: true, badge: true, sound: true)).called(2);
    });

    test('requestPermission asks for alerts, badges and sounds', () async {
      when(() => m.requestPermission(alert: true, badge: true, sound: true)).thenAnswer((_) async => _settings(AuthorizationStatus.denied));
      expect(await push.requestPermission(), isFalse);
      when(() => m.requestPermission(alert: true, badge: true, sound: true)).thenAnswer((_) async => _settings(AuthorizationStatus.authorized));
      expect(await push.requestPermission(), isTrue);
      verify(() => m.setForegroundNotificationPresentationOptions(alert: true, badge: true, sound: true)).called(2);
    });
  });

  group('token', () {
    test('Android: straight from FCM', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      when(() => m.getToken()).thenAnswer((_) async => 'fcm');
      expect(await push.token(), 'fcm');
      verifyNever(() => m.getAPNSToken());
    });

    test('iOS: waits for the APNs token first', () {
      fakeAsync((async) {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        var apnsCalls = 0;
        when(() => m.getAPNSToken()).thenAnswer((_) async => ++apnsCalls >= 3 ? 'apns' : null);
        when(() => m.getToken()).thenAnswer((_) async => 'fcm');
        String? token;
        push.token().then((t) => token = t);
        async.elapse(const Duration(seconds: 10));
        expect(token, 'fcm');
        expect(apnsCalls, 3);
      });
    });

    test('iOS: gives up waiting after five tries', () {
      fakeAsync((async) {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        var apnsCalls = 0;
        when(() => m.getAPNSToken()).thenAnswer((_) async {
          apnsCalls++;
          return null;
        });
        when(() => m.getToken()).thenAnswer((_) async => null);
        var done = false;
        push.token().then((_) => done = true);
        async.elapse(const Duration(seconds: 4));
        expect(done, isFalse);
        async.elapse(const Duration(seconds: 2));
        expect(done, isTrue);
        expect(apnsCalls, 5);
      });
    });

    test('refreshes come from FCM', () async {
      when(() => m.onTokenRefresh).thenAnswer((_) => Stream.fromIterable(['t2']));
      expect(await push.tokenRefresh.toList(), ['t2']);
    });
  });

  group('messages', () {
    test('a foreground message is shown like a background one and its data passed on', () async {
      final got = <Map<String, String>>[];
      final sub = push.foreground.listen(got.add);
      FirebaseMessagingPlatform.onMessage.add(
        const RemoteMessage(
          data: {'video_id': 'abcdefghijk', 'n': 3},
          notification: RemoteNotification(title: 'New video', body: 'From City Diaries'),
        ),
      );
      FirebaseMessagingPlatform.onMessage.add(const RemoteMessage(data: {'kind': 'silent'}));
      await Future<void>.delayed(Duration.zero);
      expect(got, [
        {'video_id': 'abcdefghijk', 'n': '3'},
        {'kind': 'silent'},
      ]);
      expect(system.shown, [('New video', 'From City Diaries', '/watch/abcdefghijk')], reason: 'a data-only message shows nothing');
      await sub.cancel();
    });

    test('taps: FCM notifications and the app\'s own shown ones, until cancelled', () async {
      final got = <Map<String, String>>[];
      final sub = push.opened.listen(got.add);
      FirebaseMessagingPlatform.onMessageOpenedApp.add(const RemoteMessage(data: {'route': '/notifications'}));
      system.taps.add('/channel/UC1');
      await Future<void>.delayed(Duration.zero);
      expect(got, [
        {'route': '/notifications'},
        {'route': '/channel/UC1'},
      ]);
      await sub.cancel();
      system.taps.add('/after');
      await Future<void>.delayed(Duration.zero);
      expect(got, hasLength(2));
    });

    test('initial message: FCM\'s first, else the shown notification\'s route, else none', () async {
      when(() => m.getInitialMessage()).thenAnswer((_) async => const RemoteMessage(data: {'video_id': 'v'}));
      expect(await push.initialMessage(), {'video_id': 'v'});
      when(() => m.getInitialMessage()).thenAnswer((_) async => null);
      system.launchRoute = '/watch/x';
      expect(await push.initialMessage(), {'route': '/watch/x'});
      system.launchRoute = null;
      expect(await push.initialMessage(), isNull);
    });

    test('settings open through the system bridge', () async {
      expect(await push.openSettings(), isTrue);
      expect(system.settingsOpened, isTrue);
    });
  });

  group('SystemNotifications failures', () {
    const channel = MethodChannel('solotube/notifications');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('a refused call is logged, never thrown', () async {
      messenger.setMockMethodCallHandler(channel, (_) async => throw PlatformException(code: 'denied'));
      final n = SystemNotifications(platform: TargetPlatform.android);
      await n.show(title: 't');
      expect(await n.openSettings(), isFalse);
    });

    test('no activity (no handler) is quiet too', () async {
      final n = SystemNotifications(platform: TargetPlatform.android);
      await n.show(body: 'b');
      expect(await n.takeLaunchRoute(), isNull);
      expect(await n.openSettings(), isFalse);
    });

    test('elsewhere there is nothing to show, launch or open', () async {
      final n = SystemNotifications(platform: TargetPlatform.linux);
      expect(await n.takeLaunchRoute(), isNull);
      expect(await n.openSettings(), isFalse);
    });
  });
}
