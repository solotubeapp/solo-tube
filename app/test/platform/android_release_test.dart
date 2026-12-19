import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:solo_tube/auth/firebase_auth_service.dart';
import 'package:solo_tube/core/app_frame.dart';
import 'package:solo_tube/core/config.dart';
import 'package:solo_tube/core/orientation.dart';
import 'package:solo_tube/data/install_secrets.dart';
import 'package:solo_tube/data/install_secrets_stub.dart' as stub;
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/features/notifications/push_messaging.dart';
import 'package:solo_tube/features/notifications/system_notifications.dart';
import 'package:solo_tube/firebase_options.dart';
import 'package:solo_tube/models/growth.dart';

/// Round 4 Android QA: Firebase on Android/iOS, release signing, backups, notifications,
/// large screens, dev networking and branding.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Firebase options (#1)', () {
    test('no --dart-define values: no options, so the native config files are used', () {
      expect(DefaultFirebaseOptions.forPlatform(TargetPlatform.android), isNull);
      expect(DefaultFirebaseOptions.forPlatform(TargetPlatform.iOS), isNull);
      expect(DefaultFirebaseOptions.projectId, 'solotube-app');
    });

    test('built only when app id, API key and sender id are all given', () {
      expect(DefaultFirebaseOptions.build(appId: '1:2:android:3', apiKey: '', senderId: '2'), isNull);
      expect(DefaultFirebaseOptions.build(appId: '', apiKey: 'AIza', senderId: '2'), isNull);
      expect(DefaultFirebaseOptions.build(appId: '1:2:android:3', apiKey: 'AIza', senderId: ''), isNull);
      final o = DefaultFirebaseOptions.build(appId: '1:2:ios:3', apiKey: 'AIza', senderId: '2', iosBundleId: 'com.solotube.soloTube')!;
      expect(o.projectId, 'solotube-app');
      expect(o.appId, '1:2:ios:3');
      expect(o.messagingSenderId, '2');
      expect(o.iosBundleId, 'com.solotube.soloTube');
      expect(o.storageBucket, isNull, reason: 'empty values are left out');
    });

    test('initialize: started, or false (never a crash) when the build has no config', () async {
      FirebaseOptions? passed;
      expect(
        await FirebaseSetup.initialize(
          init: ({FirebaseOptions? options}) async {
            passed = options;
            throw PlatformException(code: 'not-initialized', message: 'Failed to load FirebaseOptions from resource');
          },
        ),
        isFalse,
      );
      expect(passed, isNull, reason: 'no defines: Firebase reads google-services.json natively');

      const options = FirebaseOptions(apiKey: 'AIza', appId: '1:2:android:3', messagingSenderId: '2', projectId: 'solotube-app');
      var calls = 0;
      expect(
        await FirebaseSetup.initialize(
          options: options,
          init: ({FirebaseOptions? options}) async {
            calls++;
            expect(options?.appId, '1:2:android:3');
            throw StateError('stop here: no real FirebaseApp in tests');
          },
        ),
        isFalse,
      );
      expect(calls, 1);
    });

    test('Google sign-in: Android gets the web client as serverClientId, iOS its own client', () {
      final android = FirebaseAuthService.googleClientIds(TargetPlatform.android, server: 'web.apps.googleusercontent.com', ios: 'ios-client');
      expect(android.serverClientId, 'web.apps.googleusercontent.com');
      expect(android.clientId, isNull);
      final ios = FirebaseAuthService.googleClientIds(TargetPlatform.iOS, server: 'web', ios: 'ios-client');
      expect(ios.clientId, 'ios-client');
      final none = FirebaseAuthService.googleClientIds(TargetPlatform.android, server: '', ios: '');
      expect(none.serverClientId, isNull, reason: 'google-services.json default_web_client_id is used natively');
    });
  });

  group('device identity stays off backups (#6)', () {
    setUp(() => SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty());

    test('id, key and merge token live in the install store, not in the backed-up preferences', () async {
      SharedPreferences.setMockInitialValues({});
      final secrets = await AsyncInstallSecrets.open(SharedPreferencesAsync());
      final local = await LocalStore.open(secrets: secrets);
      final id = local.deviceId, key = local.deviceKey;
      await local.setPendingMerge('guest-token');
      await Future<void>.delayed(Duration.zero);

      final main = await SharedPreferences.getInstance();
      for (final k in InstallSecrets.keys) {
        expect(main.containsKey(k), isFalse, reason: '$k would be copied to a new phone');
      }
      // A new launch reads them back.
      final again = LocalStore(main, secrets: await AsyncInstallSecrets.open(SharedPreferencesAsync()));
      expect(again.deviceId, id);
      expect(again.deviceKey, key);
      expect(again.pendingMerge?.$1, 'guest-token');

      // A value set to null is gone, for this launch and the next.
      await secrets.set(InstallSecrets.keys.first, null);
      expect(secrets.get(InstallSecrets.keys.first), isNull);
      expect((await AsyncInstallSecrets.open(SharedPreferencesAsync())).get(InstallSecrets.keys.first), isNull);
    });

    test('the web build has no Android backup to keep the secrets out of', () async {
      expect(await stub.openAndroidInstallSecrets(), isNull);
    });

    test('a restored install (old phone\'s preferences, empty install store) gets a new id and key', () async {
      SharedPreferences.setMockInitialValues({'device_id': 'old-phone-id', 'device_key': 'old-phone-key', 'guest_id': 'old-guest', 'onboarded': true});
      final local = await LocalStore.open(secrets: await AsyncInstallSecrets.open(SharedPreferencesAsync()), updatedInPlace: () async => false);
      expect(local.deviceId, isNot('old-phone-id'));
      expect(local.deviceKey, isNot('old-phone-key'));
      expect(local.guestId, isNull, reason: 'a new guest, as with Firebase\'s anonymous session (QA round 5 L7)');
      expect(local.onboarded, isTrue, reason: 'learner preferences do come back');
      final main = await SharedPreferences.getInstance();
      expect(main.containsKey('device_id'), isFalse);
      expect(main.containsKey('guest_id'), isFalse);
    });

    test('an update from a build before the move keeps this phone\'s id, key and guest (QA round 5 L7)', () async {
      SharedPreferences.setMockInitialValues({
        'device_id': 'this-phone-id',
        'device_key': 'this-phone-key',
        'guest_id': 'this-guest',
        'pending_merge_token': 't',
        'pending_merge_at': DateTime.now().millisecondsSinceEpoch, // an int in older builds
        'onboarded': true,
      });
      final local = await LocalStore.open(secrets: await AsyncInstallSecrets.open(SharedPreferencesAsync()), updatedInPlace: () async => true);
      expect(local.deviceId, 'this-phone-id', reason: 'the same device for the server: no stale entry in Devices');
      expect(local.deviceKey, 'this-phone-key');
      expect(local.guestId, 'this-guest');
      expect(local.pendingMerge?.$1, 't');
      final main = await SharedPreferences.getInstance();
      for (final k in InstallSecrets.keys) {
        expect(main.containsKey(k), isFalse, reason: '$k moved out of the backed-up preferences');
      }
      // The next launch reads them from the install store.
      final again = await LocalStore.open(
        secrets: await AsyncInstallSecrets.open(SharedPreferencesAsync()),
        updatedInPlace: () async => fail('nothing left to move'),
      );
      expect(again.deviceId, 'this-phone-id');
      expect(again.guestId, 'this-guest');
    });

    test('an update never overwrites what the install store already has', () async {
      final store = SharedPreferencesAsync();
      await store.setString('device_id', 'install-id');
      SharedPreferences.setMockInitialValues({'device_id': 'stale-id', 'device_key': 'old-key'});
      final local = await LocalStore.open(secrets: await AsyncInstallSecrets.open(store), updatedInPlace: () async => true);
      expect(local.deviceId, 'install-id');
      expect(local.deviceKey, 'old-key');
    });

    test('the guest id lives in the install store too', () async {
      SharedPreferences.setMockInitialValues({});
      final local = await LocalStore.open(secrets: await AsyncInstallSecrets.open(SharedPreferencesAsync()));
      await local.setGuestId('g1');
      expect(local.guestId, 'g1');
      expect((await SharedPreferences.getInstance()).containsKey('guest_id'), isFalse);
    });

    group('updatedInPlace: the install\'s update time after its first install time', () {
      const channel = MethodChannel('solotube/install');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      tearDown(() => messenger.setMockMethodCallHandler(channel, null));

      for (final (answer, want) in [(true, true), (false, false), (null, false)]) {
        test('Android says $answer', () async {
          messenger.setMockMethodCallHandler(channel, (c) async {
            expect(c.method, 'updatedInPlace');
            return answer;
          });
          expect(await InstallSecrets.updatedInPlace(), want);
        });
      }

      test('no answer (an older activity, an error): false, so nothing from a backup is kept', () async {
        messenger.setMockMethodCallHandler(channel, (c) async => throw PlatformException(code: 'x'));
        expect(await InstallSecrets.updatedInPlace(), isFalse);
        messenger.setMockMethodCallHandler(channel, null);
        expect(await InstallSecrets.updatedInPlace(), isFalse, reason: 'MissingPluginException');
      });

      test('MainActivity answers it on its own channel', () {
        final activity = File('android/app/src/main/kotlin/com/solotube/solo_tube/MainActivity.kt').readAsStringSync();
        expect(activity, contains('const val INSTALL_CHANNEL = "solotube/install"'));
        expect(activity, contains('"updatedInPlace" -> result.success(updatedInPlace())'));
        expect(activity, contains('info.lastUpdateTime > info.firstInstallTime'));
      });
    });

    test('without an install store (iOS, web) nothing moves', () async {
      SharedPreferences.setMockInitialValues({'device_id': 'kept', 'pending_merge_token': 't', 'pending_merge_at': 1});
      final local = await LocalStore.open();
      expect(local.deviceId, 'kept');
      expect(local.pendingMerge?.$1, 't', reason: 'an int timestamp from older builds still reads');
    });

    test('backup rules: only the learner preferences file is included', () {
      for (final f in ['data_extraction_rules.xml', 'full_backup_content.xml']) {
        final xml = File('android/app/src/main/res/xml/$f').readAsStringSync();
        final included = RegExp(r'<include [^>]*path="([^"]+)"').allMatches(xml).map((m) => m.group(1)).toSet();
        expect(included, {'FlutterSharedPreferences.xml'}, reason: f);
      }
      final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
      expect(manifest, contains('android:dataExtractionRules="@xml/data_extraction_rules"'));
      expect(manifest, contains('android:fullBackupContent="@xml/full_backup_content"'));
    });
  });

  group('system notifications (#14, #15)', () {
    const channel = MethodChannel('solotube/notifications');
    final calls = <MethodCall>[];
    setUp(() {
      calls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (c) async {
        calls.add(c);
        return switch (c.method) {
          'openSettings' => true,
          'takeLaunchRoute' => '/watch/abcdefghijk',
          _ => null,
        };
      });
    });
    tearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));

    test('Android: a foreground push is shown natively with its route; empty ones are not', () async {
      final n = SystemNotifications(platform: TargetPlatform.android);
      await n.show(title: 'City Diaries posted a new video', body: 'A week in Tokyo', route: '/watch/abcdefghijk');
      await n.show(title: '', body: null);
      expect(calls.single.method, 'show');
      expect(calls.single.arguments, {'title': 'City Diaries posted a new video', 'body': 'A week in Tokyo', 'route': '/watch/abcdefghijk'});
      expect(await n.takeLaunchRoute(), '/watch/abcdefghijk');
    });

    test('iOS presents foreground pushes itself and opens Settings by URL', () async {
      Uri? launched;
      final n = SystemNotifications(
        platform: TargetPlatform.iOS,
        launch: (u) async {
          launched = u;
          return true;
        },
      );
      await n.show(title: 'x', body: 'y');
      expect(calls, isEmpty);
      expect(await n.openSettings(), isTrue);
      expect(launched.toString(), 'app-settings:');
    });

    test('without a platform given it follows the one the app runs on', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await SystemNotifications(launch: (_) async => true).show(title: 'x', body: 'y');
      expect(calls, isEmpty, reason: 'iOS shows foreground pushes itself');
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await SystemNotifications().show(title: 'x', body: 'y');
      expect(calls.single.method, 'show');
    });

    test('Android opens the app\'s notification settings through the activity', () async {
      expect(await SystemNotifications(platform: TargetPlatform.android).openSettings(), isTrue);
      expect(calls.single.method, 'openSettings');
    });

    test('taps on shown notifications come back as routes', () async {
      final n = SystemNotifications(platform: TargetPlatform.android);
      final routes = <String>[];
      final sub = n.opened.listen(routes.add);
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(const MethodCall('opened', '/channel/UCaaaaaaaaaaaaaaaaaaaaaa')),
        (_) {},
      );
      await Future<void>.delayed(Duration.zero);
      expect(routes, ['/channel/UCaaaaaaaaaaaaaaaaaaaaaa']);
      await sub.cancel();
    });

    test('the route of a shown push: the server route, else the video', () {
      expect(FirebasePushMessaging.foregroundRoute({'route': '/watch/abcdefghijk'}), '/watch/abcdefghijk');
      expect(FirebasePushMessaging.foregroundRoute({'video_id': 'abcdefghijk'}), '/watch/abcdefghijk');
      expect(FirebasePushMessaging.foregroundRoute({'route': 'https://x'}), isNull);
      expect(FirebasePushMessaging.foregroundRoute({}), isNull);
    });

    test('manifest: monochrome FCM icon and colour, TTS engine visible, INTERNET declared, app label', () {
      final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
      expect(manifest, contains('android:label="Solo Tube"'));
      expect(manifest, contains('android.permission.INTERNET'));
      expect(manifest, contains('android.intent.action.TTS_SERVICE'));
      expect(manifest, contains('com.google.firebase.messaging.default_notification_icon'));
      expect(manifest, contains('@drawable/ic_stat_solotube'));
      expect(manifest, contains('com.google.firebase.messaging.default_notification_color'));
      expect(manifest, contains('android:enableOnBackInvokedCallback="true"'));
      for (final d in ['mdpi', 'hdpi', 'xhdpi', 'xxhdpi', 'xxxhdpi']) {
        expect(File('android/app/src/main/res/drawable-$d/ic_stat_solotube.png').existsSync(), isTrue, reason: d);
        expect(File('android/app/src/main/res/mipmap-$d/ic_launcher_foreground.png').existsSync(), isTrue, reason: d);
      }
      expect(File('android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml').readAsStringSync(), contains('<monochrome'));
      final splash = File('android/app/src/main/res/values-v31/styles.xml').readAsStringSync();
      expect(splash, contains('windowSplashScreenBackground'));
      expect(File('android/app/src/main/res/values/colors.xml').readAsStringSync(), contains('#FF212121'));
    });
  });

  group('app links (QA round 5 Android L5)', () {
    // Every long link a share card can carry (when no short /s/ link can be made).
    final targets = <ShareTarget>[
      const VideoShare('abcdefghijk', at: 12),
      const SentenceShare('abcdefghijk', cue: 3, startSec: 8.4),
      const ClipShare('a3daddc3f644'),
      const WordShare('commute', videoId: 'abcdefghijk', at: 4),
      const WordShare('commute'),
      const StreakShare(tzOffsetMinutes: 420),
    ];

    test('the Android app-link filter covers every share card\'s long link', () {
      final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
      final filter = RegExp(r'<intent-filter android:autoVerify="true">([\s\S]*?)</intent-filter>').firstMatch(manifest)!.group(1)!;
      final paths = RegExp(r'android:path="([^"]+)"').allMatches(filter).map((m) => m.group(1)!).toSet();
      final prefixes = RegExp(r'android:pathPrefix="([^"]+)"').allMatches(filter).map((m) => m.group(1)!).toSet();
      for (final t in targets) {
        final path = Uri.parse(t.path).path;
        expect(paths.contains(path) || prefixes.any(path.startsWith), isTrue, reason: '${t.path} opens in the browser, not the app');
      }
    });

    test('so does the iOS apple-app-site-association template', () {
      final aasa = File('../deploy/links/apple-app-site-association.template.json').readAsStringSync();
      final patterns = RegExp(r'\{"/": "([^"]+)"\}').allMatches(aasa).map((m) => m.group(1)!).toSet();
      bool covered(String path) => patterns.any((p) => p.endsWith('/*') ? path.startsWith(p.substring(0, p.length - 1)) : p == path);
      for (final t in targets) {
        expect(covered(Uri.parse(t.path).path), isTrue, reason: t.path);
      }
    });
  });

  group('release build config (#2, #9)', () {
    test('release signing from key.properties, strict in CI, no template TODOs', () {
      final gradle = File('android/app/build.gradle.kts').readAsStringSync();
      expect(gradle, isNot(contains('TODO')));
      expect(gradle, contains('applicationId = "com.solotube.solo_tube"'));
      expect(gradle, contains('namespace = "com.solotube.solo_tube"'));
      expect(gradle, contains('rootProject.file("key.properties")'));
      expect(gradle, contains('if (file("google-services.json").exists())'));
      expect(gradle, contains('apply(from = "release_preflight.gradle.kts")'));
      expect(File('android/settings.gradle.kts').readAsStringSync(), contains('id("com.google.gms.google-services") version'));
      final ignore = File('android/.gitignore').readAsStringSync();
      expect(ignore, allOf(contains('key.properties'), contains('**/*.jks'), contains('**/*.keystore')));
    });

    test('release preflight (QA round 5 Android L6): key, Firebase and Google sign-in; bundles fail', () {
      final preflight = File('android/app/release_preflight.gradle.kts').readAsStringSync();
      expect(preflight, contains('rootProject.file("key.properties")'));
      // The Firebase values the app reads (lib/firebase_options.dart), else the services file.
      for (final define in ['FIREBASE_ANDROID_APP_ID', 'FIREBASE_API_KEY_ANDROID', 'FIREBASE_MESSAGING_SENDER_ID', 'GOOGLE_SERVER_CLIENT_ID']) {
        expect(preflight, contains('"$define"'), reason: define);
        expect(File('lib/firebase_options.dart').readAsStringSync(), contains("'$define'"), reason: '$define is a define the app reads');
      }
      expect(preflight, contains('project.file("google-services.json").exists()'));
      expect(preflight, contains('defines["DATA_SOURCE"] != "static"'));
      // An app bundle is strict unless RELEASE_STRICT=0; an APK only with RELEASE_STRICT=1.
      expect(preflight, contains('val strict = strictEnv == "1" || (bundle && strictEnv != "0")'));
      expect(preflight, contains('it.endsWith("bundleRelease")'));
      expect(preflight, contains('throw GradleException('));
    });

    test('cleartext HTTP only in debug builds and only to the dev hosts', () {
      expect(File('android/app/src/main/AndroidManifest.xml').readAsStringSync(), isNot(contains('usesCleartextTraffic')));
      expect(File('android/app/src/debug/AndroidManifest.xml').readAsStringSync(), contains('@xml/network_security_config'));
      final nsc = File('android/app/src/debug/res/xml/network_security_config.xml').readAsStringSync();
      expect(nsc, contains('<base-config cleartextTrafficPermitted="false" />'));
      expect(RegExp(r'<domain[^>]*>([^<]+)</domain>').allMatches(nsc).map((m) => m.group(1)).toSet(), {'10.0.2.2', 'localhost', '127.0.0.1'});
    });

    test('dev API base: the emulator reaches the host at 10.0.2.2', () {
      expect(AppConfig.devApiBase('', platform: TargetPlatform.android), 'http://10.0.2.2:8080');
      expect(AppConfig.devApiBase('', platform: TargetPlatform.iOS), 'http://localhost:8080');
      expect(AppConfig.devApiBase('', platform: null), 'http://localhost:8080');
      expect(AppConfig.devApiBase('https://api.example', platform: TargetPlatform.android), 'https://api.example');
    });

    test('web: Chrome\'s address bar colour is the tag the engine updates', () {
      expect(File('web/index.html').readAsStringSync(), contains('<meta id="flutterweb-theme" name="theme-color"'));
    });
  });

  group('large screens (#8)', () {
    Future<Size> columnSize(WidgetTester tester, Size window) async {
      final screen = window.shortestSide;
      tester.view.physicalSize = window;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      Size? seen;
      await tester.pumpWidget(
        MaterialApp(
          home: AppFrame(
            dark: true,
            screenShortestSide: screen,
            child: Builder(
              builder: (context) {
                seen = MediaQuery.sizeOf(context);
                return const SizedBox.expand(key: ValueKey('page'));
              },
            ),
          ),
        ),
      );
      expect(tester.getSize(find.byKey(const ValueKey('page'))).width, seen!.width, reason: 'MediaQuery matches the column');
      return seen!;
    }

    testWidgets('phones use the whole width', (tester) async {
      expect((await columnSize(tester, const Size(412, 915))).width, 412);
    });

    testWidgets('a tablet or unfolded foldable shows a centered tablet-width column', (tester) async {
      expect((await columnSize(tester, const Size(1280, 800))).width, AppFrame.tabletMaxWidth);
      expect((await columnSize(tester, const Size(800, 1280))).width, 800);
    });

    testWidgets('the player fullscreen uses the whole window', (tester) async {
      AppOrientation.appControlsOverride = false;
      addTearDown(() => AppOrientation.appControlsOverride = null);
      await AppOrientation.enterVideoFullscreen();
      addTearDown(() => AppOrientation.videoFullscreen.value = false);
      expect((await columnSize(tester, const Size(1280, 800))).width, 1280);
    });

    test('the players never go fullscreen on their own when the window is landscape', () {
      for (final f in ['lib/features/player/player_screen.dart', 'lib/core/platform/youtube_embed.dart']) {
        expect(File(f).readAsStringSync(), contains('autoFullScreen: false'), reason: f);
      }
    });
  });
}
