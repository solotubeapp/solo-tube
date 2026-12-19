import 'package:flutter_test/flutter_test.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';
import 'package:url_launcher_platform_interface/link.dart';

/// The system's link opener in memory: records each URL, or fails when [error] is set.
class FakeUrlLauncher extends UrlLauncherPlatform {
  final opened = <(String, PreferredLaunchMode)>[];
  Object? error;

  @override
  LinkDelegate? get linkDelegate => null;

  @override
  Future<bool> canLaunch(String url) async => true;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    if (error != null) throw error!;
    opened.add((url, options.mode));
    return true;
  }
}

/// Installs a [FakeUrlLauncher] for the rest of the test.
FakeUrlLauncher useFakeUrlLauncher() {
  final before = UrlLauncherPlatform.instance;
  final fake = FakeUrlLauncher();
  UrlLauncherPlatform.instance = fake;
  addTearDown(() => UrlLauncherPlatform.instance = before);
  return fake;
}
