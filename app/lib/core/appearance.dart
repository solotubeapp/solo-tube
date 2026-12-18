import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'providers.dart';

/// Settings > App > Appearance: System / Light / Dark. Saved on the device and
/// mirrored to the account settings (`theme_mode`); defaults to System.
class ThemeModeNotifier extends Notifier<ThemeMode> {
  static const key = 'theme_mode';

  static ThemeMode parse(Object? v) => switch (v) {
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    _ => ThemeMode.system,
  };

  @override
  ThemeMode build() => parse(ref.read(localStoreProvider).settings[key]);

  Future<void> set(ThemeMode mode) async {
    if (mode == state) return;
    state = mode;
    await ref.read(localStoreProvider).mergeSettings({key: mode.name});
    try {
      await ref.read(repositoryProvider).updateSettings({key: mode.name});
    } catch (_) {
      // Offline or signed out: the device keeps the choice.
    }
  }
}

final themeModeProvider = NotifierProvider<ThemeModeNotifier, ThemeMode>(ThemeModeNotifier.new);
