import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/core/entitlements.dart';
import 'package:solo_tube/features/premium/devices_screen.dart';
import 'package:solo_tube/models/premium.dart';

import '../support/fakes.dart';
import '../support/harness.dart';

final now = DateTime(2026, 12, 18, 9);
final until = DateTime.utc(2027, 6, 18);

PremiumDevice dev(String id, String name, {String platform = 'android', Duration ago = const Duration(days: 1), bool self = false}) =>
    PremiumDevice(id: id, platform: platform, name: name, lastSeen: now.subtract(ago), thisDevice: self);

FakeRepo premiumRepo({required List<PremiumDevice> devices, DeviceAccess access = DeviceAccess.ok, int removalsLeft = 3}) => FakeRepo()
  ..entitlementAnswer = Entitlement(isPremium: access == DeviceAccess.ok, accountPremium: true, premiumUntil: until, device: access)
  ..deviceList = DeviceList(devices: devices, max: 3, removalsLeft: removalsLeft, thisDevice: access);

void main() {
  testWidgets('Settings > Devices: this device, others with Sign out, usage and rules', (tester) async {
    final repo = premiumRepo(
      devices: [
        dev('me', 'iPhone 15 Pro', platform: 'ios', ago: Duration.zero, self: true),
        dev('mac', 'Chrome on MacBook', platform: 'web', ago: const Duration(days: 2)),
      ],
    );
    await pumpApp(tester, location: '/settings/devices', now: now, repo: repo);
    await tester.pumpAndSettle();
    expect(find.text('2 of 3 used'), findsOneWidget);
    expect(find.text('This device'), findsOneWidget);
    expect(find.text('Solo Tube app · Active now'), findsOneWidget);
    expect(find.text('Web · active 2 days ago'), findsOneWidget);
    expect(find.textContaining('removed automatically'), findsOneWidget);
    expect(find.byKey(const ValueKey('device-signout-me')), findsNothing, reason: 'this device is not signed out from here');

    await tester.tap(find.byKey(const ValueKey('device-signout-mac')));
    await tester.pumpAndSettle();
    expect(find.text('Sign out Chrome on MacBook?'), findsOneWidget);
    expect(find.textContaining('2 more devices in the next 30 days'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('device-remove-confirm')));
    await tester.pumpAndSettle();
    expect(repo.removed, [('mac', false)]);
    expect(find.text('1 of 3 used'), findsOneWidget);
    expect(find.text('Chrome on MacBook was signed out of Premium'), findsOneWidget);
  });

  testWidgets('removal limit reached: told, nothing removed', (tester) async {
    final repo = premiumRepo(devices: [dev('me', 'Pixel 8', self: true), dev('b', 'iPad Air')], removalsLeft: 0);
    await pumpApp(tester, location: '/settings/devices', now: now, repo: repo);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('device-signout-b')));
    await tester.pumpAndSettle();
    expect(find.textContaining('signed out 3 devices in the last 30 days'), findsOneWidget);
    expect(repo.removed, isEmpty);
  });

  testWidgets('Free accounts: every device works, Premium explained', (tester) async {
    await pumpApp(tester, location: '/settings/devices', now: now, light: true);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('devices-free')), findsOneWidget);
    expect(find.text('Free works on all your devices'), findsOneWidget);
    await tester.tap(find.text('See Premium'));
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byKey(const ValueKey('premium-highlight')), matching: find.textContaining('3 devices')), findsOneWidget);
  });

  testWidgets('device limit: pick a device, sign it out, Premium moves here', (tester) async {
    final repo = premiumRepo(
      access: DeviceAccess.limit,
      devices: [
        dev('a', 'Galaxy S23', ago: const Duration(hours: 2)),
        dev('b', 'Chrome on Windows', platform: 'web', ago: const Duration(days: 12)),
        dev('c', 'iPad Air', platform: 'ios', ago: const Duration(days: 1)),
      ],
    );
    final h = await pumpApp(tester, location: '/settings', now: now, repo: repo);
    await h.container.read(entitlementProvider.notifier).refresh();
    GoRouter.of(tester.element(find.byType(Scaffold).first)).push('/devices/limit');
    await tester.pumpAndSettle();
    expect(find.text('Premium is already on 3 devices'), findsOneWidget);
    expect(find.text('Android device'), findsNothing);
    expect(find.text('Web · active 12 days ago'), findsOneWidget);
    expect(find.textContaining('(3 left)'), findsOneWidget);
    expect(find.text('Pick a device to sign out'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('pick-b')));
    await tester.pumpAndSettle();
    expect(find.text('Sign out Chrome on Windows'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('device-limit-cta')));
    await tester.pumpAndSettle();
    expect(repo.removed, [('b', true)]);
    expect(h.container.read(entitlementProvider).isPremium, isTrue);
    expect(find.byType(DeviceLimitScreen), findsNothing, reason: 'closes once Premium is on here');
    expect(find.text('Premium is on for this device'), findsOneWidget);
  });

  testWidgets('device limit: keep Free here is remembered for this Premium period', (tester) async {
    final repo = premiumRepo(access: DeviceAccess.limit, devices: [dev('a', 'A'), dev('b', 'B'), dev('c', 'C')]);
    final h = await pumpApp(tester, location: '/settings', now: now, repo: repo);
    await h.container.read(entitlementProvider.notifier).refresh();
    GoRouter.of(tester.element(find.byType(Scaffold).first)).push('/devices/limit');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('device-limit-free')));
    await tester.pumpAndSettle();
    expect(find.byType(DeviceLimitScreen), findsNothing);
    expect(h.local.deviceLimitDismissed, until.toIso8601String());
    expect(repo.removed, isEmpty);
  });

  testWidgets('device limit with no removals left: the button is off and says why', (tester) async {
    final repo = premiumRepo(access: DeviceAccess.limit, removalsLeft: 0, devices: [dev('a', 'A'), dev('b', 'B'), dev('c', 'C')]);
    repo.removalLimit = true;
    await pumpApp(tester, location: '/devices/limit', now: now, repo: repo, light: true);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('pick-a')));
    await tester.pumpAndSettle();
    expect(find.textContaining('(0 left)'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('device-limit-cta')));
    await tester.pumpAndSettle();
    expect(repo.removed, isEmpty);
  });

  testWidgets('signed out from another device with a free place: use Premium here again', (tester) async {
    final repo = premiumRepo(access: DeviceAccess.removed, devices: [dev('a', 'A')]);
    final h = await pumpApp(tester, location: '/devices/limit', now: now, repo: repo);
    await tester.pumpAndSettle();
    expect(find.text('This device was signed out of Premium'), findsOneWidget);
    await tester.tap(find.text('Use Premium on this device'));
    await tester.pumpAndSettle();
    expect(repo.calls, contains('claim'));
    expect(h.container.read(entitlementProvider).isPremium, isTrue);
  });

  testWidgets('Settings shows Devices; the dev Premium switch is a debug-build switch', (tester) async {
    final h = await pumpApp(tester, location: '/settings', now: now);
    expect(find.byKey(const ValueKey('settings-devices')), findsOneWidget);
    expect(find.text('All devices'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dev-premium')));
    await tester.pumpAndSettle();
    expect(h.container.read(entitlementProvider).isPremium, isTrue);
    expect(jsonDecode(h.local.settings.isEmpty ? '{}' : jsonEncode(h.local.settings))['dev_premium'], isTrue);
  });

  testWidgets('device limit opened without Premium (Free, static preview): explains, no device choice', (tester) async {
    await pumpApp(tester, location: '/devices/limit', now: now);
    await tester.pumpAndSettle();
    expect(find.text('Free works on all your devices'), findsOneWidget);
    expect(find.byKey(const ValueKey('device-limit-cta')), findsNothing);
    expect(find.byKey(const ValueKey('device-limit-free')), findsNothing);
  });

  for (final light in [false, true]) {
    testWidgets('a guest is offered to sign in, Premium second (${light ? 'light' : 'dark'})', (tester) async {
      await pumpApp(tester, location: '/settings/devices', now: now, light: light);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('devices-sign-in')), findsOneWidget);
      expect(find.textContaining('You’re using Solo Tube as a guest'), findsOneWidget);
      expect(find.text('See Premium'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('devices-sign-in')));
      await tester.pumpAndSettle();
      expect(find.text('route:signin'), findsOneWidget);
    });
  }

  testWidgets('a signed-in Free account sees no sign-in button', (tester) async {
    await pumpApp(
      tester,
      location: '/settings/devices',
      now: now,
      auth: FakeAuth(state: const AuthState(AuthKind.account, uid: 'u1')),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('devices-free')), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-sign-in')), findsNothing);
    expect(find.text('See Premium'), findsOneWidget);
  });

  testWidgets('the device limit screen offers a guest sign-in too', (tester) async {
    await pumpApp(tester, location: '/devices/limit', now: now);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('devices-sign-in')), findsOneWidget);
  });

  testWidgets('Back from a deep-linked /settings/devices goes to Settings', (tester) async {
    await pumpApp(tester, location: '/settings/devices', now: now);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.byType(DevicesScreen), findsNothing);
    expect(find.text('Settings'), findsWidgets);
  });
}
