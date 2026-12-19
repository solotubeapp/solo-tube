import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';

import '../data/local_store.dart';
import 'platform/app_platform.dart';

/// This install (or web browser) as the server knows it: Premium is used on at most 3
/// devices per account (wave 3), and every API request names its device.
class DeviceIdentity {
  const DeviceIdentity({required this.id, required this.platform, required this.name, this.appVersion = appVersion_, this.key = ''});

  /// Generated once and kept on the device (LocalStore.deviceId).
  final String id;

  /// The install's secret key (LocalStore.deviceKey): the server binds it to [id] the
  /// first time it sees the device, and a request with the id but another key counts
  /// as no device. Never shown to the learner; the server only returns device handles.
  final String key;

  /// ios | android | web | other.
  final String platform;

  /// "iPhone 15 Pro", "Galaxy S23", "Chrome on Mac".
  final String name;
  final String appVersion;

  static const appVersion_ = String.fromEnvironment('APP_VERSION', defaultValue: '0.1.0');

  Map<String, String> get headers => {
    'X-Device-Id': id,
    if (key.isNotEmpty) 'X-Device-Key': key,
    'X-Platform': platform,
    if (name.isNotEmpty) 'X-Device-Name': _ascii(name),
    'X-App-Version': appVersion,
  };

  /// HTTP header values must be Latin-1; device names can hold anything.
  static String _ascii(String s) {
    final out = s.replaceAll(RegExp(r'[^\x20-\x7E]'), '').trim();
    return out.length > 64 ? out.substring(0, 64) : out;
  }

  /// Reads the device name; never fails (an unknown name is just empty).
  static Future<DeviceIdentity> load(LocalStore local, {@visibleForTesting DeviceInfoPlugin? info}) async {
    final platform = AppPlatform.isWeb
        ? 'web'
        : switch (defaultTargetPlatform) {
            TargetPlatform.iOS => 'ios',
            TargetPlatform.android => 'android',
            _ => 'other',
          };
    var name = '';
    try {
      final plugin = info ?? DeviceInfoPlugin();
      if (AppPlatform.isWeb) {
        final w = await plugin.webBrowserInfo;
        name = webName(w.browserName.name, w.platform ?? '', w.userAgent ?? '');
      } else if (defaultTargetPlatform == TargetPlatform.iOS) {
        final i = await plugin.iosInfo;
        name = i.modelName.isNotEmpty ? i.modelName : i.model;
      } else if (defaultTargetPlatform == TargetPlatform.android) {
        final a = await plugin.androidInfo;
        name = a.model.isEmpty ? '' : (a.model.toLowerCase().startsWith(a.manufacturer.toLowerCase()) ? a.model : '${_cap(a.manufacturer)} ${a.model}');
      }
    } catch (_) {}
    return DeviceIdentity(id: local.deviceId, key: local.deviceKey, platform: platform, name: name);
  }

  static String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

  /// "Chrome on Mac", "Safari on iPhone" from what the browser reports.
  @visibleForTesting
  static String webName(String browser, String platform, String userAgent) {
    final b = switch (browser) {
      'chrome' => 'Chrome',
      'safari' => 'Safari',
      'firefox' => 'Firefox',
      'edge' => 'Edge',
      'opera' => 'Opera',
      'samsungInternet' => 'Samsung Internet',
      _ => 'Browser',
    };
    final ua = userAgent.toLowerCase();
    final os = ua.contains('iphone')
        ? 'iPhone'
        : ua.contains('ipad')
        ? 'iPad'
        : ua.contains('android')
        ? 'Android'
        : (platform.toLowerCase().startsWith('mac') || ua.contains('mac os'))
        ? 'Mac'
        : (platform.toLowerCase().startsWith('win') || ua.contains('windows'))
        ? 'Windows'
        : ua.contains('linux')
        ? 'Linux'
        : '';
    return os.isEmpty ? b : '$b on $os';
  }
}
