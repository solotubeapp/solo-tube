import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/core/orientation.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    AppOrientation.appControlsOverride = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      calls.add(c);
      return null;
    });
  });
  tearDown(() {
    AppOrientation.appControlsOverride = null;
    AppOrientation.videoFullscreen.value = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  List<Object?> orientations() => [
    for (final c in calls)
      if (c.method == 'SystemChrome.setPreferredOrientations') c.arguments,
  ];

  test('the app is locked to portrait and drawn edge to edge', () async {
    await AppOrientation.lockPortrait();
    expect(orientations(), [
      ['DeviceOrientation.portraitUp'],
    ]);
    expect(calls.any((c) => c.method == 'SystemChrome.setEnabledSystemUIMode' && c.arguments == 'SystemUiMode.edgeToEdge'), isTrue);
  });

  test('videoFullscreen follows the player fullscreen (wide layouts use the whole window then)', () async {
    await AppOrientation.enterVideoFullscreen();
    expect(AppOrientation.videoFullscreen.value, isTrue);
    await AppOrientation.exitVideoFullscreen();
    expect(AppOrientation.videoFullscreen.value, isFalse);
  });

  test('the player fullscreen turns sideways and hides the bars; leaving it restores portrait and the bars', () async {
    await AppOrientation.enterVideoFullscreen();
    expect(orientations().last, ['DeviceOrientation.landscapeLeft', 'DeviceOrientation.landscapeRight']);
    expect(calls.any((c) => c.method == 'SystemChrome.setEnabledSystemUIMode' && c.arguments == 'SystemUiMode.immersiveSticky'), isTrue);

    calls.clear();
    await AppOrientation.exitVideoFullscreen();
    expect(orientations(), [
      ['DeviceOrientation.portraitUp'],
    ]);
    final bars = calls.firstWhere((c) => c.method == 'SystemChrome.setEnabledSystemUIMode');
    expect(bars.arguments, 'SystemUiMode.edgeToEdge', reason: 'status and navigation bars back, edge to edge (SDK 35+)');
  });

  test('the web leaves orientation to the browser', () async {
    AppOrientation.appControlsOverride = false;
    await AppOrientation.lockPortrait();
    await AppOrientation.enterVideoFullscreen();
    expect(calls, isEmpty);
  });

  test('native config: Android starts in portrait, iOS lists portrait first and keeps landscape for the player', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    expect(manifest, contains('android:screenOrientation="portrait"'));
    final plist = File('ios/Runner/Info.plist').readAsStringSync();
    final iphone = RegExp(r'<key>UISupportedInterfaceOrientations</key>\s*<array>(.*?)</array>', dotAll: true).firstMatch(plist)!.group(1)!;
    final listed = RegExp(r'<string>(\w+)</string>').allMatches(iphone).map((m) => m.group(1)).toList();
    expect(listed.first, 'UIInterfaceOrientationPortrait');
    expect(listed, containsAll(['UIInterfaceOrientationLandscapeLeft', 'UIInterfaceOrientationLandscapeRight']));
    expect(listed, isNot(contains('UIInterfaceOrientationPortraitUpsideDown')));
  });
}
