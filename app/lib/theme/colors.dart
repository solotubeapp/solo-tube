import 'package:material_ui/material_ui.dart';

/// Brand tokens from the approved design (Figma variables + design canvas).
abstract final class StColors {
  static const green = Color(0xFF21CA59);
  static const greenDeep = Color(0xFF1E3326); // pressed/selected chip background
  static const greenInk = Color(0xFF0B2416);
  static const gold = Color(0xFFF2D06B); // native-language text only
  static const goldDim = Color(0xFF8C8470);
  static const black = Color(0xFF000000); // player is always dark

  // Dark theme
  static const bg = Color(0xFF212121);
  static const surface = Color(0xFF2C2C2C);
  static const raised = Color(0xFF363636);
  static const raised2 = Color(0xFF383838);
  static const sheet = Color(0xFF2A2A2A);
  static const border = Color(0xFF3D3D3D);
  static const divider = Color(0xFF363636);
  static const text = Color(0xFFFAFAFA);
  static const text2 = Color(0xFFD0D0D0);
  static const muted = Color(0xFFB0B0B0);
  static const faint = Color(0xFF616161);

  // Light theme
  static const lBg = Color(0xFFFAFAFA);
  static const lSurface = Color(0xFFFFFFFF);
  static const lRaised = Color(0xFFEDEDED);
  static const lBorder = Color(0xFFE0E0E0);
  static const lText = Color(0xFF212121);
  static const lMuted = Color(0xFF616161);
}

/// Semantic colors that differ between light and dark.
@immutable
class StPalette extends ThemeExtension<StPalette> {
  const StPalette({
    required this.bg,
    required this.surface,
    required this.raised,
    required this.border,
    required this.text,
    required this.text2,
    required this.muted,
    required this.primaryFill,
    required this.primaryInk,
  });

  final Color bg, surface, raised, border, text, text2, muted, primaryFill, primaryInk;

  static const dark = StPalette(
    bg: StColors.bg,
    surface: StColors.surface,
    raised: StColors.raised,
    border: StColors.border,
    text: StColors.text,
    text2: StColors.text2,
    muted: StColors.muted,
    primaryFill: StColors.text,
    primaryInk: StColors.bg,
  );

  static const light = StPalette(
    bg: StColors.lBg,
    surface: StColors.lSurface,
    raised: StColors.lRaised,
    border: StColors.lBorder,
    text: StColors.lText,
    text2: Color(0xFF424242),
    muted: StColors.lMuted,
    primaryFill: StColors.lText,
    primaryInk: StColors.lBg,
  );

  @override
  StPalette copyWith() => this;

  @override
  StPalette lerp(ThemeExtension<StPalette>? other, double t) => t < 0.5 ? this : (other as StPalette? ?? this);
}

extension StPaletteX on BuildContext {
  StPalette get pal => Theme.of(this).extension<StPalette>() ?? StPalette.dark;
}
