import 'package:material_ui/material_ui.dart';

import 'colors.dart';

ThemeData buildTheme(Brightness b) => b == Brightness.dark ? _dark : _light;

/// Built once: the player and Clips wrap their subtree in the dark theme on every
/// build, and MaterialApp compares themes by identity.
final ThemeData _dark = _build(StPalette.dark);
final ThemeData _light = _build(StPalette.light);

ThemeData _build(StPalette p) {
  final b = p.brightness;
  var scheme = ColorScheme.fromSeed(seedColor: StColors.green, brightness: b, surface: p.bg, primary: StColors.green, onSurface: p.text);
  if (b == Brightness.light) {
    // The seed's tonal palette tints light surfaces green; keep them neutral, and use
    // the readable green wherever Material draws primary as text (text buttons,
    // selected chips, focused fields).
    scheme = scheme.copyWith(
      primary: p.accent,
      onPrimary: StColors.lBg,
      onSurfaceVariant: p.muted,
      surfaceContainerLowest: StColors.lBg,
      surfaceContainerLow: const Color(0xFFF7F7F7),
      surfaceContainer: p.surface,
      surfaceContainerHigh: StColors.lBg,
      surfaceContainerHighest: p.raised,
      secondaryContainer: p.accentSoft,
      onSecondaryContainer: p.text,
      outline: const Color(0xFFBDBDBD),
      outlineVariant: p.border,
    );
  }
  final base = ThemeData(
    brightness: b,
    useMaterial3: true,
    fontFamily: 'Inter',
    scaffoldBackgroundColor: p.bg,
    colorScheme: scheme,
    dividerColor: b == Brightness.light ? p.border : null,
    splashFactory: InkSparkle.splashFactory,
    extensions: [p],
  );
  return base.copyWith(
    textTheme: base.textTheme.apply(bodyColor: p.text, displayColor: p.text, fontFamily: 'Inter'),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      // Dark in both themes, like the platform's own toasts.
      backgroundColor: b == Brightness.dark ? p.raised : StColors.lText,
      contentTextStyle: TextStyle(color: b == Brightness.dark ? p.text : StColors.lBg, fontSize: 14, fontFamily: 'Inter'),
      actionTextColor: StColors.green,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    // Switches keep the brand green fill in both themes (it is not text).
    switchTheme: b == Brightness.light
        ? SwitchThemeData(
            trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? StColors.green : null),
            trackOutlineColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? StColors.green : null),
          )
        : null,
    bottomSheetTheme: const BottomSheetThemeData(backgroundColor: Colors.transparent, elevation: 0),
  );
}
