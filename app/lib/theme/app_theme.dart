import 'package:material_ui/material_ui.dart';

import 'colors.dart';

ThemeData buildTheme(Brightness b) {
  final p = b == Brightness.dark ? StPalette.dark : StPalette.light;
  final base = ThemeData(
    brightness: b,
    useMaterial3: true,
    fontFamily: 'Inter',
    scaffoldBackgroundColor: p.bg,
    colorScheme: ColorScheme.fromSeed(
      seedColor: StColors.green,
      brightness: b,
      surface: p.bg,
      primary: StColors.green,
      onSurface: p.text,
    ),
    splashFactory: InkSparkle.splashFactory,
    extensions: [p],
  );
  return base.copyWith(
    textTheme: base.textTheme.apply(bodyColor: p.text, displayColor: p.text, fontFamily: 'Inter'),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: p.raised,
      contentTextStyle: TextStyle(color: p.text, fontSize: 14, fontFamily: 'Inter'),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    bottomSheetTheme: const BottomSheetThemeData(backgroundColor: Colors.transparent, elevation: 0),
  );
}
