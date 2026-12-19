import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/features/premium/devices_screen.dart';
import 'package:solo_tube/models/premium.dart';

import '../support/fakes.dart';
import '../support/harness.dart';

final now = DateTime(2026, 12, 18, 9);
final until = DateTime.utc(2027, 6, 18);

PremiumDevice dev(String id, String name, {bool self = false}) =>
    PremiumDevice(id: id, platform: 'android', name: name, lastSeen: now.subtract(const Duration(days: 1)), thisDevice: self);

/// Devices whose list can fail to load, and whose removals and claims can fail.
class _Repo extends FakeRepo {
  int failLoads = 0;
  Object? removeError;
  Object? claimError;
  Entitlement? claimAnswer;

  @override
  Future<DeviceList> devices() async {
    if (failLoads > 0) {
      failLoads--;
      throw offlineError();
    }
    return super.devices();
  }

  @override
  Future<DeviceList> removeDevice(String deviceId, {bool claim = false}) async {
    final e = removeError;
    if (e != null) throw e;
    return super.removeDevice(deviceId, claim: claim);
  }

  @override
  Future<Entitlement> claimDevice() async {
    final e = claimError;
    if (e != null) throw e;
    final answer = claimAnswer;
    if (answer != null) {
      calls.add('claim');
      return entitlementAnswer = answer;
    }
    return super.claimDevice();
  }
}

_Repo _repo({required List<PremiumDevice> devices, DeviceAccess access = DeviceAccess.ok, int removalsLeft = 3}) => _Repo()
  ..entitlementAnswer = Entitlement(isPremium: access == DeviceAccess.ok, accountPremium: true, premiumUntil: until, device: access)
  ..deviceList = DeviceList(devices: devices, max: 3, removalsLeft: removalsLeft, thisDevice: access);

void main() {
  group('Settings > Devices', () {
    testWidgets('this device signed out: a banner leads to the device choice', (tester) async {
      final repo = _repo(access: DeviceAccess.removed, devices: [dev('a', 'Galaxy S23')]);
      await pumpApp(tester, location: '/settings/devices', now: now, repo: repo);
      await tester.pumpAndSettle();
      expect(find.text('This device was signed out of Premium.'), findsOneWidget);
      await tester.tap(find.text('Use here'));
      await tester.pumpAndSettle();
      expect(find.byType(DeviceLimitScreen), findsOneWidget);
    });

    testWidgets('at the limit: the banner says Premium is not here yet', (tester) async {
      final repo = _repo(access: DeviceAccess.limit, devices: [dev('a', 'A'), dev('b', 'B'), dev('c', 'C')]);
      await pumpApp(tester, location: '/settings/devices', now: now, repo: repo);
      await tester.pumpAndSettle();
      expect(find.text('Premium isn’t on this device yet.'), findsOneWidget);
    });

    testWidgets('an account with Premium but no device yet', (tester) async {
      final repo = _repo(access: DeviceAccess.limit, devices: const []);
      await pumpApp(tester, location: '/settings/devices', now: now, repo: repo);
      await tester.pumpAndSettle();
      expect(find.text('No devices use Premium yet.'), findsOneWidget);
      expect(find.text('0 of 3 used'), findsOneWidget);
    });

    testWidgets('a list that fails to load can be tried again', (tester) async {
      final repo = _repo(devices: [dev('me', 'Pixel 8', self: true)])..failLoads = 1000;
      await pumpApp(tester, location: '/settings/devices', now: now, repo: repo);
      await tester.pumpAndSettle();
      expect(find.text('Try again'), findsOneWidget);
      repo.failLoads = 0;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('1 of 3 used'), findsOneWidget);
    });

    testWidgets('pull to refresh reloads the list', (tester) async {
      final repo = _repo(devices: [dev('me', 'Pixel 8', self: true)]);
      await pumpApp(tester, location: '/settings/devices', now: now, repo: repo);
      await tester.pumpAndSettle();
      repo.deviceList = DeviceList(devices: [dev('me', 'Pixel 8', self: true), dev('b', 'iPad')], max: 3, removalsLeft: 3, thisDevice: DeviceAccess.ok);
      await tester.fling(find.byType(ListView), const Offset(0, 400), 1000);
      await tester.pumpAndSettle();
      expect(find.text('2 of 3 used'), findsOneWidget);
    });

    testWidgets('the server refuses a sign-out (limit reached meanwhile): told, list kept', (tester) async {
      final repo = _repo(devices: [dev('me', 'Pixel 8', self: true), dev('b', 'iPad Air')])..removeError = const DeviceRemovalLimitException();
      await pumpApp(tester, location: '/settings/devices', now: now, repo: repo);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('device-signout-b')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('device-remove-confirm')));
      await tester.pumpAndSettle();
      expect(find.text('You’ve signed out 3 devices in the last 30 days. Try again later.'), findsOneWidget);
      expect(find.text('2 of 3 used'), findsOneWidget);
    });

    testWidgets('a sign-out that fails on the network keeps the sheet open with the reason', (tester) async {
      final repo = _repo(devices: [dev('me', 'Pixel 8', self: true), dev('b', 'iPad Air')])..removeError = offlineError();
      await pumpApp(tester, location: '/settings/devices', now: now, repo: repo);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('device-signout-b')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('device-remove-confirm')));
      await tester.pumpAndSettle();
      expect(find.text('Couldn’t sign the device out. Check your connection and try again.'), findsOneWidget);
    });
  });

  group('device limit page', () {
    testWidgets('another device took the last place: the full list and a request to pick', (tester) async {
      final full = DeviceList(devices: [dev('a', 'A'), dev('b', 'B'), dev('c', 'C')], max: 3, removalsLeft: 3, thisDevice: DeviceAccess.limit);
      final repo = _repo(access: DeviceAccess.removed, devices: [dev('a', 'A')])..claimError = DeviceLimitException(full);
      await pumpApp(tester, location: '/devices/limit', now: now, repo: repo);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use Premium on this device'));
      await tester.pumpAndSettle();
      expect(find.text('Another device took the last place. Pick a device to sign out.'), findsOneWidget);
      expect(find.text('Pick a device to sign out'), findsOneWidget);
    });

    testWidgets('removal limit hit while signing out: told to wait or keep Free', (tester) async {
      final repo = _repo(access: DeviceAccess.limit, devices: [dev('a', 'A'), dev('b', 'B'), dev('c', 'C')])..removeError = const DeviceRemovalLimitException();
      await pumpApp(tester, location: '/devices/limit', now: now, repo: repo);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('pick-a')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('device-limit-cta')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Try again later, or keep going with Free here.'), findsOneWidget);
    });

    testWidgets('a claim the server answers without Premium (it ended meanwhile) leaves the page usable', (tester) async {
      final repo = _repo(access: DeviceAccess.removed, devices: [dev('a', 'A')])
        ..claimAnswer = const Entitlement(isPremium: false, accountPremium: false, device: DeviceAccess.ok);
      await pumpApp(tester, location: '/devices/limit', now: now, repo: repo);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use Premium on this device'));
      await tester.pumpAndSettle();
      expect(repo.calls.where((c) => c == 'claim'), hasLength(1));
      expect(find.byType(DeviceLimitScreen), findsOneWidget, reason: 'not sent on as if Premium were on');
      expect(find.text('Premium is on for this device'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing, reason: 'no longer busy');
    });

    testWidgets('a network failure says to check the connection', (tester) async {
      final repo = _repo(access: DeviceAccess.removed, devices: [dev('a', 'A')])..claimError = offlineError();
      await pumpApp(tester, location: '/devices/limit', now: now, repo: repo);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use Premium on this device'));
      await tester.pumpAndSettle();
      expect(find.text('Something went wrong. Check your connection and try again.'), findsOneWidget);
    });

    testWidgets('a list that fails to load can be tried again', (tester) async {
      final repo = _repo(access: DeviceAccess.limit, devices: [dev('a', 'A'), dev('b', 'B'), dev('c', 'C')])..failLoads = 1000;
      await pumpApp(tester, location: '/devices/limit', now: now, repo: repo);
      await tester.pumpAndSettle();
      repo.failLoads = 0;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('Pick a device to sign out'), findsOneWidget);
    });

    testWidgets('no Premium on the account: Premium is offered instead', (tester) async {
      final h = await pumpApp(tester, location: '/devices/limit', now: now);
      await tester.pumpAndSettle();
      await tester.tap(find.text('See Premium'));
      await tester.pumpAndSettle();
      expect(find.byType(DeviceLimitScreen), findsNothing);
      expect(find.textContaining('3 devices'), findsWidgets);
      expect(h.repo.calls, isNot(contains('claim')));
    });
  });
}
