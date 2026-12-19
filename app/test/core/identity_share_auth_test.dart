import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/auth/local_auth.dart';
import 'package:solo_tube/core/device_identity.dart';
import 'package:solo_tube/core/share_link.dart';
import 'package:solo_tube/data/local_store.dart';

import '../support/fake_browser.dart';

const _deviceInfo = MethodChannel('dev.fluttercommunity.plus/device_info');
const _share = MethodChannel('dev.fluttercommunity.plus/share');

Map<String, Object?> _android({required String manufacturer, required String model}) => {
  'version': {'codename': 'REL', 'incremental': '1', 'release': '15', 'sdkInt': 35},
  for (final k in ['board', 'bootloader', 'brand', 'device', 'display', 'fingerprint', 'hardware', 'host', 'id', 'product', 'tags', 'type']) k: 'x',
  'manufacturer': manufacturer,
  'model': model,
  'time': 0,
  'isPhysicalDevice': true,
  'freeDiskSize': 0,
  'totalDiskSize': 0,
  'isLowRamDevice': false,
  'physicalRamSize': 0,
  'availableRamSize': 0,
};

Map<String, Object?> _ios({required String model, required String modelName}) => {
  'name': 'Phone',
  'systemName': 'iOS',
  'systemVersion': '18.0',
  'model': model,
  'modelName': modelName,
  'localizedModel': model,
  'isPhysicalDevice': true,
  'physicalRamSize': 0,
  'availableRamSize': 0,
  'isiOSAppOnMac': false,
  'isiOSAppOnVision': false,
  'freeDiskSize': 0,
  'totalDiskSize': 0,
  'utsname': {'sysname': 'Darwin', 'nodename': 'n', 'release': 'r', 'version': 'v', 'machine': 'iPhone17,1'},
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late LocalStore local;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    local = await LocalStore.open();
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(_deviceInfo, null);
    messenger.setMockMethodCallHandler(_share, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  group('DeviceIdentity.load', () {
    Future<DeviceIdentity> load(TargetPlatform p, Object? Function() info) async {
      debugDefaultTargetPlatformOverride = p;
      messenger.setMockMethodCallHandler(_deviceInfo, (c) async => info());
      return DeviceIdentity.load(local);
    }

    test('Android: the manufacturer is added unless the model already starts with it', () async {
      var d = await load(TargetPlatform.android, () => _android(manufacturer: 'samsung', model: 'SM-S921B'));
      expect((d.platform, d.name), ('android', 'Samsung SM-S921B'));
      d = await load(TargetPlatform.android, () => _android(manufacturer: 'Google', model: 'google Pixel 9'));
      expect(d.name, 'google Pixel 9');
      d = await load(TargetPlatform.android, () => _android(manufacturer: '', model: 'Phone'));
      expect(d.name, 'Phone', reason: 'no manufacturer: the model alone');
      d = await load(TargetPlatform.android, () => _android(manufacturer: 'x', model: ''));
      expect(d.name, '');
    });

    test('iOS: the marketing name, else the model', () async {
      var d = await load(TargetPlatform.iOS, () => _ios(model: 'iPhone', modelName: 'iPhone 16 Pro'));
      expect((d.platform, d.name), ('ios', 'iPhone 16 Pro'));
      d = await load(TargetPlatform.iOS, () => _ios(model: 'iPhone', modelName: ''));
      expect(d.name, 'iPhone');
    });

    test('the id and key are the install’s; a failing plugin leaves the name empty', () async {
      final d = await load(TargetPlatform.android, () => throw PlatformException(code: 'boom'));
      expect(d.name, '');
      expect(d.id, local.deviceId);
      expect(d.key, local.deviceKey);
      expect(d.key, isNotEmpty);
    });

    test('other platforms report "other" with no name', () async {
      final d = await load(TargetPlatform.linux, () => fail('not asked'));
      expect((d.platform, d.name), ('other', ''));
    });

    test('web: the browser and system the page reports', () async {
      useWeb();
      final info = DeviceInfoPlugin.setMockInitialValues(
        webBrowserInfo: WebBrowserInfo(
          appCodeName: 'Mozilla',
          appName: 'Netscape',
          appVersion: '5.0',
          deviceMemory: 8,
          language: 'vi',
          languages: const ['vi'],
          platform: 'MacIntel',
          product: 'Gecko',
          productSub: '20030107',
          userAgent: 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36',
          vendor: 'Google Inc.',
          vendorSub: '',
          maxTouchPoints: 0,
          hardwareConcurrency: 8,
        ),
      );
      final d = await DeviceIdentity.load(local, info: info);
      expect((d.platform, d.name), ('web', 'Chrome on Mac'));
    });

    test('webName covers every browser and system', () {
      expect(DeviceIdentity.webName('opera', '', 'Mozilla/5.0 (X11; Linux x86_64)'), 'Opera on Linux');
      expect(DeviceIdentity.webName('samsungInternet', '', 'Mozilla/5.0 (Linux; Android 14)'), 'Samsung Internet on Android');
      expect(DeviceIdentity.webName('firefox', '', 'Mozilla/5.0 (iPad; CPU OS 17_0)'), 'Firefox on iPad');
      expect(DeviceIdentity.webName('unknown', '', ''), 'Browser');
    });
  });

  group('LocalAuthService', () {
    test('starts with no one, then makes one guest and keeps it', () async {
      final auth = LocalAuthService(local);
      expect(auth.current.kind, AuthKind.none);
      expect(await auth.idToken(), isNull);
      final events = <AuthState>[];
      final sub = auth.changes.listen(events.add);
      await auth.ensureGuest();
      final uid = auth.current.uid!;
      expect(uid, startsWith('anon-'));
      expect(auth.current.kind, AuthKind.guest);
      expect(await auth.idToken(forceRefresh: true), 'dev:$uid');
      await auth.ensureGuest();
      expect(auth.current.uid, uid, reason: 'the same guest');
      await Future<void>.delayed(Duration.zero);
      expect(events.map((e) => e.uid), [uid]);
      await sub.cancel();
    });

    test('every sign-in route explains that the preview is guest-only', () async {
      final auth = LocalAuthService(local);
      expect(auth.usesApple, isFalse);
      expect({auth.supportsApple, auth.supportsGoogle, auth.supportsEmail}, hasLength(1));
      for (final call in <Future<Object?> Function()>[
        auth.signInWithGoogle,
        auth.signInWithApple,
        auth.appleAuthorizationCode,
        () => auth.startEmail('a@b.c'),
        () => auth.verifyEmail('a@b.c', '123456'),
      ]) {
        await expectLater(call(), throwsA(isA<AuthException>().having((e) => '$e', 'message', contains('guest'))));
      }
      await auth.signOut(); // nothing to do
    });
  });

  group('shareLink', () {
    String? clip;
    void clipboard({bool fail = false}) {
      clip = null;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (c) async {
        if (c.method == 'Clipboard.setData') {
          if (fail) throw PlatformException(code: 'denied');
          clip = (c.arguments as Map)['text'] as String?;
        }
        return null;
      });
    }

    test('opens the system share sheet with the text and link', () async {
      MethodCall? call;
      messenger.setMockMethodCallHandler(_share, (c) async {
        call = c;
        return 'dev.fluttercommunity.plus/share/success';
      });
      clipboard();
      final out = await shareLink(title: 'T', text: 'Learn with me', url: 'https://x.y/i/ab');
      expect(out, ShareOutcome.shared);
      expect((call!.arguments as Map)['text'], 'Learn with me\nhttps://x.y/i/ab');
      expect((call!.arguments as Map)['subject'], 'T');
      expect(clip, isNull);
    });

    test('copies when there is no share sheet, and fails when the clipboard refuses too', () async {
      messenger.setMockMethodCallHandler(_share, (c) async => throw PlatformException(code: 'no sheet'));
      clipboard();
      expect(await shareLink(title: 'T', text: 'Only text'), ShareOutcome.copied);
      expect(clip, 'Only text', reason: 'no link: no trailing newline');
      clipboard(fail: true);
      expect(await shareLink(title: 'T', text: 'x', url: 'u'), ShareOutcome.failed);
    });

    test("web: the browser's share sheet, else a copy", () async {
      final host = useWeb(host: FakeBrowserHost())!;
      clipboard();
      expect(await shareLink(title: 'T', text: 'Learn with me', url: 'https://x.y/i/ab'), ShareOutcome.shared);
      expect(host.shares.single.url, 'https://x.y/i/ab');
      expect(clip, isNull);
      host.navigator = {}; // desktop Firefox: no Web Share
      expect(await shareLink(title: 'T', text: 'Learn with me', url: 'https://x.y/i/ab'), ShareOutcome.copied);
      expect(clip, 'Learn with me\nhttps://x.y/i/ab');
    });

    testWidgets('showShareOutcome tells the learner, except when the sheet opened', (t) async {
      late BuildContext ctx;
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (c) {
                ctx = c;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      showShareOutcome(ctx, ShareOutcome.shared);
      await t.pump();
      expect(find.byType(SnackBar), findsNothing);
      showShareOutcome(ctx, ShareOutcome.copied);
      await t.pump();
      expect(find.text('Link copied'), findsOneWidget);
      showShareOutcome(ctx, ShareOutcome.failed);
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      expect(find.text("Couldn't share or copy the link on this device."), findsOneWidget);
    });
  });
}
