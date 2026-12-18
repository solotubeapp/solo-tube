import 'package:material_ui/material_ui.dart';

/// Brand tokens from the approved design (Figma variables + design canvas).
///
/// These are the *dark* values. Screens that follow the app theme read colors from
/// [StPalette] (`context.pal`) instead; the raw constants here are for surfaces that
/// stay dark in both themes: the video player, the fullscreen player and Clips.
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
  static const danger = Color(0xFFFF8A80);

  // Light theme (design canvas "Light mode & themes": bg #FFFFFF, text #212121,
  // green text #11873A, gold text #8A6100). Text is never #0F0F0F.
  static const lBg = Color(0xFFFFFFFF);
  static const lSurface = Color(0xFFF2F2F2);
  static const lRaised = Color(0xFFE8E8E8);
  static const lBorder = Color(0xFFE0E0E0);
  static const lText = Color(0xFF212121);
  static const lText2 = Color(0xFF3A3A3A);
  static const lMuted = Color(0xFF616161);
  static const lFaint = Color(0xFF9E9E9E);

  /// Green for text and icons on light backgrounds. #21CA59 is 2.2:1 on white, so
  /// in light mode it is only used as a fill (switches, progress, badges). This
  /// darker green (the design's #11873A, a shade deeper) is 5.3:1 on white, 4.8:1
  /// on [lSurface] and 4.7:1 on [lGreenSoft] (WCAG AA).
  static const lGreen = Color(0xFF137B3A);
  static const lGreenSoft = Color(0xFFE3F6EA);

  /// Vietnamese text on light backgrounds: #F2D06B is unreadable on white, this
  /// gold is 5.5:1 on white and 4.9:1 on [lSurface].
  static const lGold = Color(0xFF8A6100);
  static const lGoldDim = Color(0xFF7A6A3A); // 4.8:1 on lSurface
  static const lDanger = Color(0xFFC62828);
}

/// Semantic colors that differ between light and dark.
@immutable
class StPalette extends ThemeExtension<StPalette> {
  const StPalette({
    required this.brightness,
    required this.bg,
    required this.surface,
    required this.raised,
    required this.raised2,
    required this.sheet,
    required this.border,
    required this.text,
    required this.text2,
    required this.muted,
    required this.faint,
    required this.handle,
    required this.track,
    required this.primaryFill,
    required this.primaryInk,
    required this.accent,
    required this.accentSoft,
    required this.native,
    required this.nativeDim,
    required this.danger,
  });

  final Brightness brightness;

  /// Page background, cards, raised controls and the selected/"on" fill.
  final Color bg, surface, raised, raised2;

  /// Bottom sheets and dialogs.
  final Color sheet;
  final Color border;

  /// Main text, secondary text, captions and hints, and decorative icons.
  final Color text, text2, muted, faint;

  /// Bottom-sheet grab handle; inactive track of sliders and progress bars.
  final Color handle, track;

  /// The high-emphasis button (white in dark, #212121 in light) and its label.
  final Color primaryFill, primaryInk;

  /// Brand green as text or icon (readable on [bg] and [surface]) and its soft fill.
  final Color accent, accentSoft;

  /// Native-language (Vietnamese) text and its dimmed form.
  final Color native, nativeDim;

  /// Destructive actions and errors.
  final Color danger;

  bool get isDark => brightness == Brightness.dark;

  static const dark = StPalette(
    brightness: Brightness.dark,
    bg: StColors.bg,
    surface: StColors.surface,
    raised: StColors.raised,
    raised2: StColors.raised2,
    sheet: StColors.sheet,
    border: StColors.border,
    text: StColors.text,
    text2: StColors.text2,
    muted: StColors.muted,
    faint: StColors.faint,
    handle: Color(0xFF5A5A5A),
    track: Color(0xFF4A4A4A),
    primaryFill: StColors.text,
    primaryInk: StColors.bg,
    accent: StColors.green,
    accentSoft: StColors.greenDeep,
    native: StColors.gold,
    nativeDim: StColors.goldDim,
    danger: StColors.danger,
  );

  static const light = StPalette(
    brightness: Brightness.light,
    bg: StColors.lBg,
    surface: StColors.lSurface,
    raised: StColors.lRaised,
    raised2: StColors.lGreenSoft,
    sheet: StColors.lBg,
    border: StColors.lBorder,
    text: StColors.lText,
    text2: StColors.lText2,
    muted: StColors.lMuted,
    faint: StColors.lFaint,
    handle: Color(0xFFC8C8C8),
    track: Color(0xFFD6D6D6),
    primaryFill: StColors.lText,
    primaryInk: StColors.lBg,
    accent: StColors.lGreen,
    accentSoft: StColors.lGreenSoft,
    native: StColors.lGold,
    nativeDim: StColors.lGoldDim,
    danger: StColors.lDanger,
  );

  @override
  StPalette copyWith() => this;

  @override
  StPalette lerp(ThemeExtension<StPalette>? other, double t) {
    if (other is! StPalette) return this;
    Color c(Color a, Color b) => Color.lerp(a, b, t)!;
    return StPalette(
      brightness: t < 0.5 ? brightness : other.brightness,
      bg: c(bg, other.bg),
      surface: c(surface, other.surface),
      raised: c(raised, other.raised),
      raised2: c(raised2, other.raised2),
      sheet: c(sheet, other.sheet),
      border: c(border, other.border),
      text: c(text, other.text),
      text2: c(text2, other.text2),
      muted: c(muted, other.muted),
      faint: c(faint, other.faint),
      handle: c(handle, other.handle),
      track: c(track, other.track),
      primaryFill: c(primaryFill, other.primaryFill),
      primaryInk: c(primaryInk, other.primaryInk),
      accent: c(accent, other.accent),
      accentSoft: c(accentSoft, other.accentSoft),
      native: c(native, other.native),
      nativeDim: c(nativeDim, other.nativeDim),
      danger: c(danger, other.danger),
    );
  }
}

extension StPaletteX on BuildContext {
  StPalette get pal => Theme.of(this).extension<StPalette>() ?? StPalette.dark;
}
