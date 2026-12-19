import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'install_secrets_stub.dart' if (dart.library.io) 'install_secrets_native.dart' as platform;
import '../core/platform/app_platform.dart';

/// Values that belong to this app install and must never move to another phone with a
/// backup or a device-to-device transfer: the device id and key the server counts for
/// the 3-device Premium limit, the short-lived guest-merge token, and the guest id of
/// builds without Firebase (a restored phone starts a new guest, as Firebase's
/// anonymous session, which is never backed up, does; QA round 5 Android L7).
///
/// On Android they live in their own preferences file (solotube_install.xml), which
/// res/xml/data_extraction_rules.xml and full_backup_content.xml leave out of backups,
/// so a restored install generates a new id and key. Elsewhere they stay in the main
/// preferences ([PrefsInstallSecrets]).
abstract interface class InstallSecrets {
  static const keys = {'device_id', 'device_key', 'pending_merge_token', 'pending_merge_at', 'guest_id'};

  String? get(String key);

  /// Stores [value]; null removes the key.
  Future<void> set(String key, String? value);

  /// The platform's store, or null to keep the values in the main preferences.
  static Future<InstallSecrets?> forThisDevice() async {
    if (AppPlatform.isWeb || defaultTargetPlatform != TargetPlatform.android) return null;
    return platform.openAndroidInstallSecrets();
  }

  /// Whether this install was updated since it was first installed (Android:
  /// lastUpdateTime after firstInstallTime). Then values in the main preferences are
  /// this phone's own, from a build before they moved; on a fresh install they came
  /// with a backup of another phone. False when it can't tell.
  static Future<bool> updatedInPlace({MethodChannel channel = const MethodChannel('solotube/install')}) async {
    try {
      return await channel.invokeMethod<bool>('updatedInPlace') ?? false;
    } catch (_) {
      return false;
    }
  }
}

/// In the main SharedPreferences, as before (iOS, web, tests).
class PrefsInstallSecrets implements InstallSecrets {
  PrefsInstallSecrets(this._p);
  final SharedPreferences _p;

  @override
  String? get(String key) => _p.get(key)?.toString();

  @override
  Future<void> set(String key, String? value) => value == null ? _p.remove(key) : _p.setString(key, value);
}

/// Read once at start, then served from memory; writes go through to [store].
class AsyncInstallSecrets implements InstallSecrets {
  AsyncInstallSecrets._(this._store, this._cache);
  final SharedPreferencesAsync _store;
  final Map<String, String> _cache;

  static Future<AsyncInstallSecrets> open(SharedPreferencesAsync store) async {
    final all = await store.getAll(allowList: InstallSecrets.keys);
    return AsyncInstallSecrets._(store, {
      for (final e in all.entries)
        if (e.value is String) e.key: e.value! as String,
    });
  }

  @override
  String? get(String key) => _cache[key];

  @override
  Future<void> set(String key, String? value) async {
    if (value == null) {
      _cache.remove(key);
      await _store.remove(key);
    } else {
      _cache[key] = value;
      await _store.setString(key, value);
    }
  }
}
