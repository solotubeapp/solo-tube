import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_android/shared_preferences_android.dart';

import 'install_secrets.dart';

/// Android: the classic SharedPreferences file `solotube_install.xml`, excluded from Auto
/// Backup and device transfer (only FlutterSharedPreferences.xml is included).
Future<InstallSecrets?> openAndroidInstallSecrets() => AsyncInstallSecrets.open(
  SharedPreferencesAsync(
    options: const SharedPreferencesAsyncAndroidOptions(
      backend: SharedPreferencesAndroidBackendLibrary.SharedPreferences,
      originalSharedPreferencesOptions: AndroidSharedPreferencesStoreOptions(fileName: 'solotube_install'),
    ),
  ),
);
