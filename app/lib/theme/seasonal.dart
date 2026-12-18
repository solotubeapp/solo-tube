import 'package:material_ui/material_ui.dart';

import 'colors.dart';
import 'seasonal_art.dart';

/// Seasonal themes (wave 3): Noel, New Year, Tết, Trung thu and Halloween.
///
/// The server decides which pack is active (GET /v1/config/theme, or theme.json in the
/// static preview) and may override its colors; the app ships each pack's header art,
/// emblem and effect, so it ignores ids it does not know. A pack only themes Home (art,
/// light effect, playlist banner) and share cards. The player, fullscreen and Clips
/// stay dark and unthemed, and the logo is never recolored.

/// The known pack ids (same as the backend's internal/seasonal).
abstract final class SeasonalIds {
  static const noel = 'noel';
  static const newYear = 'new_year';
  static const tet = 'tet';
  static const trungThu = 'trung_thu';
  static const halloween = 'halloween';
  static const all = [noel, newYear, tet, trungThu, halloween];
}

/// The small light effect a pack may play on Home.
enum SeasonalEffect {
  none,
  snow,
  fireworks,
  blossoms,
  lanterns,
  bats;

  static SeasonalEffect parse(Object? v) => SeasonalEffect.values.firstWhere((e) => e.name == v, orElse: () => SeasonalEffect.none);
}

/// A pack's accents for one brightness. Text colors meet WCAG AA (4.5:1) on what they
/// are drawn on (test/seasonal/seasonal_theme_test.dart).
@immutable
class SeasonalColors {
  const SeasonalColors({
    required this.accent,
    required this.bannerFrom,
    required this.bannerTo,
    required this.bannerBorder,
    required this.bannerTitle,
    required this.bannerBody,
    required this.badgeFill,
    required this.badgeInk,
  });

  /// Text or icon accent on the page background ([StPalette.bg] / [StPalette.surface]).
  final Color accent;

  /// The playlist banner: gradient, 1 px border, title and subtitle.
  final Color bannerFrom, bannerTo, bannerBorder, bannerTitle, bannerBody;

  /// The square badge on the banner and the emblem drawn on it.
  final Color badgeFill, badgeInk;

  static Color? _hex(Object? v) {
    if (v is! String || !RegExp(r'^#[0-9A-Fa-f]{6}$').hasMatch(v)) return null;
    return Color(0xFF000000 | int.parse(v.substring(1), radix: 16));
  }

  /// Server colors over [base]: a missing or malformed value keeps the built-in one.
  factory SeasonalColors.fromJson(Object? json, SeasonalColors base) {
    final j = json is Map ? json : const {};
    return SeasonalColors(
      accent: _hex(j['accent']) ?? base.accent,
      bannerFrom: _hex(j['banner_from']) ?? base.bannerFrom,
      bannerTo: _hex(j['banner_to']) ?? base.bannerTo,
      bannerBorder: _hex(j['banner_border']) ?? base.bannerBorder,
      bannerTitle: _hex(j['banner_title']) ?? base.bannerTitle,
      bannerBody: _hex(j['banner_body']) ?? base.bannerBody,
      badgeFill: _hex(j['badge_fill']) ?? base.badgeFill,
      badgeInk: _hex(j['badge_ink']) ?? base.badgeInk,
    );
  }

  static String _str(Color c) => '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

  Map<String, Object?> toJson() => {
    'accent': _str(accent),
    'banner_from': _str(bannerFrom),
    'banner_to': _str(bannerTo),
    'banner_border': _str(bannerBorder),
    'banner_title': _str(bannerTitle),
    'banner_body': _str(bannerBody),
    'badge_fill': _str(badgeFill),
    'badge_ink': _str(badgeInk),
  };
}

/// One seasonal theme with the window in which it is shown.
@immutable
class SeasonalPack {
  const SeasonalPack({
    required this.id,
    required this.name,
    required this.startsAt,
    required this.endsAt,
    required this.effect,
    required this.dark,
    required this.light,
    this.effectsAllowed = true,
    this.playlistTitle = '',
    this.playlistSubtitle = '',
    this.playlistCount = 0,
    this.playlistVideoIds = const [],
    this.playlistSample = false,
    this.forced = false,
  });

  final String id, name;

  /// The window [startsAt, endsAt).
  final DateTime startsAt, endsAt;
  final SeasonalEffect effect;

  /// False when the server switched animations off for everyone.
  final bool effectsAllowed;
  final SeasonalColors dark, light;
  final String playlistTitle, playlistSubtitle;

  /// Videos in the themed playlist (API); the static preview lists [playlistVideoIds].
  final int playlistCount;
  final List<String> playlistVideoIds;

  /// The static preview's playlist is a sample of its small catalog.
  final bool playlistSample;

  /// Shown because an admin forced it.
  final bool forced;

  bool activeAt(DateTime t) => !t.isBefore(startsAt) && t.isBefore(endsAt);

  SeasonalColors colors(Brightness b) => b == Brightness.dark ? dark : light;

  int get videoCount => playlistVideoIds.isNotEmpty ? playlistVideoIds.length : playlistCount;
  bool get hasPlaylist => playlistTitle.isNotEmpty && videoCount > 0;

  SeasonalPack copyWith({DateTime? startsAt, DateTime? endsAt, bool? effectsAllowed, bool? forced}) => SeasonalPack(
    id: id,
    name: name,
    startsAt: startsAt ?? this.startsAt,
    endsAt: endsAt ?? this.endsAt,
    effect: effect,
    dark: dark,
    light: light,
    effectsAllowed: effectsAllowed ?? this.effectsAllowed,
    playlistTitle: playlistTitle,
    playlistSubtitle: playlistSubtitle,
    playlistCount: playlistCount,
    playlistVideoIds: playlistVideoIds,
    playlistSample: playlistSample,
    forced: forced ?? this.forced,
  );

  /// Parses a pack from the API or theme.json. Null for an unknown id or a missing or
  /// empty window, so a bad config shows no theme rather than a broken one.
  static SeasonalPack? fromJson(Object? json, {bool effectsAllowed = true}) {
    if (json is! Map) return null;
    final base = SeasonalCatalog.builtIn(json['id']);
    if (base == null) return null;
    final start = DateTime.tryParse(json['starts_at'] as String? ?? '');
    final end = DateTime.tryParse(json['ends_at'] as String? ?? '');
    if (start == null || end == null || !end.isAfter(start)) return null;
    final pl = json['playlist'] is Map ? json['playlist'] as Map : const {};
    return SeasonalPack(
      id: base.id,
      name: json['name'] as String? ?? base.name,
      startsAt: start,
      endsAt: end,
      effect: json.containsKey('effect') ? SeasonalEffect.parse(json['effect']) : base.effect,
      effectsAllowed: effectsAllowed && json['effects'] != false,
      dark: SeasonalColors.fromJson(json['dark'], base.dark),
      light: SeasonalColors.fromJson(json['light'], base.light),
      playlistTitle: pl['title'] as String? ?? base.playlistTitle,
      playlistSubtitle: pl['subtitle'] as String? ?? base.playlistSubtitle,
      playlistCount: (pl['count'] as num?)?.toInt() ?? 0,
      playlistVideoIds: [for (final v in (pl['video_ids'] as List? ?? const [])) '$v'],
      playlistSample: pl['sample'] == true,
      forced: json['forced'] == true,
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'starts_at': startsAt.toUtc().toIso8601String(),
    'ends_at': endsAt.toUtc().toIso8601String(),
    'effect': effect.name,
    'effects': effectsAllowed,
    'forced': forced,
    'dark': dark.toJson(),
    'light': light.toJson(),
    'playlist': {'title': playlistTitle, 'subtitle': playlistSubtitle, 'count': playlistCount, 'video_ids': playlistVideoIds, 'sample': playlistSample},
  };

  /// The share card look for this pack (share cards are images, drawn dark).
  ShareCardTheme get shareCard => ShareCardTheme(
    id: id,
    background: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [dark.bannerFrom, dark.bannerTo]),
    accent: dark.bannerTitle,
    foreground: StColors.text,
    secondary: dark.bannerBody,
    decoration: SeasonalArtPainter(packId: id, brightness: Brightness.dark),
  );
}

/// The pack shown at [now]: the first (earliest-starting) pack whose window contains it.
SeasonalPack? resolveSeasonalPack(Iterable<SeasonalPack> packs, DateTime now) {
  SeasonalPack? best;
  for (final p in packs) {
    if (p.activeAt(now) && (best == null || p.startsAt.isBefore(best.startsAt))) best = p;
  }
  return best;
}

/// The look of a share card (story image). Another feature's share cards accept it:
/// [ShareCardTheme.standard] outside a season, `pack.shareCard` during one.
@immutable
class ShareCardTheme {
  const ShareCardTheme({required this.id, required this.background, required this.accent, required this.foreground, required this.secondary, this.decoration});

  /// 'standard' or the pack id.
  final String id;

  /// Card background.
  final Gradient background;

  /// Highlight (the word, the quote mark); readable on [background].
  final Color accent;

  /// Main and secondary text on [background].
  final Color foreground, secondary;

  /// Corner art drawn over the background (top-right), if any.
  final CustomPainter? decoration;

  static const standard = ShareCardTheme(
    id: 'standard',
    background: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFF2A2A2A), Color(0xFF0E0E0E)]),
    accent: StColors.green,
    foreground: StColors.text,
    secondary: StColors.muted,
  );

  static ShareCardTheme forPack(SeasonalPack? pack) => pack?.shareCard ?? standard;
}

/// The packs the app knows, with the same default colors as the backend. A server pack
/// is laid over these (colors it sends win); the static preview and the debug preview
/// (?theme=tet) use them directly.
abstract final class SeasonalCatalog {
  static SeasonalPack? builtIn(Object? id) => _packs[id];

  static SeasonalPack _p(String id, String name, SeasonalEffect effect, SeasonalColors dark, SeasonalColors light, String title, String subtitle) =>
      SeasonalPack(
        id: id,
        name: name,
        startsAt: DateTime.utc(2000),
        endsAt: DateTime.utc(2000, 1, 2),
        effect: effect,
        dark: dark,
        light: light,
        playlistTitle: title,
        playlistSubtitle: subtitle,
      );

  static final Map<Object?, SeasonalPack> _packs = {
    SeasonalIds.noel: _p(
      SeasonalIds.noel,
      'Noel',
      SeasonalEffect.snow,
      const SeasonalColors(
        accent: Color(0xFFF2A7A0),
        bannerFrom: Color(0xFF0E3B2C),
        bannerTo: Color(0xFF155238),
        bannerBorder: Color(0xFFC9A45C),
        bannerTitle: Color(0xFFF6E7B4),
        bannerBody: Color(0xFFD3E6DA),
        badgeFill: Color(0xFFC9A45C),
        badgeInk: Color(0xFF0E3B2C),
      ),
      const SeasonalColors(
        accent: Color(0xFFB3261E),
        bannerFrom: Color(0xFFEEF6F1),
        bannerTo: Color(0xFFE0EFE6),
        bannerBorder: Color(0xFFC9A45C),
        bannerTitle: Color(0xFF0E3B2C),
        bannerBody: Color(0xFF2F4F40),
        badgeFill: Color(0xFF155238),
        badgeInk: Color(0xFFF6E7B4),
      ),
      'Christmas playlist',
      'Holiday stories, songs and traditions',
    ),
    SeasonalIds.newYear: _p(
      SeasonalIds.newYear,
      'New Year',
      SeasonalEffect.fireworks,
      const SeasonalColors(
        accent: Color(0xFFF2D06B),
        bannerFrom: Color(0xFF141B3A),
        bannerTo: Color(0xFF24306A),
        bannerBorder: Color(0xFFC9A45C),
        bannerTitle: Color(0xFFFFE3A3),
        bannerBody: Color(0xFFD5DAF0),
        badgeFill: Color(0xFFC9A45C),
        badgeInk: Color(0xFF141B3A),
      ),
      const SeasonalColors(
        accent: Color(0xFF8A6100),
        bannerFrom: Color(0xFFEFF1FA),
        bannerTo: Color(0xFFE2E6F6),
        bannerBorder: Color(0xFFC9A45C),
        bannerTitle: Color(0xFF1E2A5E),
        bannerBody: Color(0xFF3A4470),
        badgeFill: Color(0xFF24306A),
        badgeInk: Color(0xFFFFE3A3),
      ),
      'New Year playlist',
      'Fresh starts, goals and good habits',
    ),
    SeasonalIds.tet: _p(
      SeasonalIds.tet,
      'Tết',
      SeasonalEffect.blossoms,
      const SeasonalColors(
        accent: Color(0xFFF7C873),
        bannerFrom: Color(0xFF5A1414),
        bannerTo: Color(0xFF8A1F1F),
        bannerBorder: Color(0xFFB8862B),
        bannerTitle: Color(0xFFFFE7A3),
        bannerBody: Color(0xFFF5D9C8),
        badgeFill: Color(0xFFB8862B),
        badgeInk: Color(0xFF5A1414),
      ),
      const SeasonalColors(
        accent: Color(0xFFA8201A),
        bannerFrom: Color(0xFFFDEEE6),
        bannerTo: Color(0xFFF9DFD2),
        bannerBorder: Color(0xFFD9A54A),
        bannerTitle: Color(0xFF7A1515),
        bannerBody: Color(0xFF5E3427),
        badgeFill: Color(0xFF8A1F1F),
        badgeInk: Color(0xFFFFE7A3),
      ),
      'Tết playlist',
      'Lunar New Year around the world',
    ),
    SeasonalIds.trungThu: _p(
      SeasonalIds.trungThu,
      'Trung thu',
      SeasonalEffect.lanterns,
      const SeasonalColors(
        accent: Color(0xFFFFB86B),
        bannerFrom: Color(0xFF1B1E3F),
        bannerTo: Color(0xFF302B5E),
        bannerBorder: Color(0xFFE89A3C),
        bannerTitle: Color(0xFFFFD9A0),
        bannerBody: Color(0xFFE0DAF0),
        badgeFill: Color(0xFFE89A3C),
        badgeInk: Color(0xFF1B1E3F),
      ),
      const SeasonalColors(
        accent: Color(0xFF9A4A00),
        bannerFrom: Color(0xFFFFF5E8),
        bannerTo: Color(0xFFFDE8CC),
        bannerBorder: Color(0xFFE89A3C),
        bannerTitle: Color(0xFF5C2C00),
        bannerBody: Color(0xFF5A4030),
        badgeFill: Color(0xFF302B5E),
        badgeInk: Color(0xFFFFD9A0),
      ),
      'Mid-Autumn playlist',
      'Moon festivals, mooncakes and stories',
    ),
    SeasonalIds.halloween: _p(
      SeasonalIds.halloween,
      'Halloween',
      SeasonalEffect.bats,
      const SeasonalColors(
        accent: Color(0xFFFFA552),
        bannerFrom: Color(0xFF1F1430),
        bannerTo: Color(0xFF3A1F4D),
        bannerBorder: Color(0xFFE07B24),
        bannerTitle: Color(0xFFFFC48A),
        bannerBody: Color(0xFFE3D6EE),
        badgeFill: Color(0xFFE07B24),
        badgeInk: Color(0xFF1F1430),
      ),
      const SeasonalColors(
        accent: Color(0xFF9C4200),
        bannerFrom: Color(0xFFFFF2E8),
        bannerTo: Color(0xFFFBE4D3),
        bannerBorder: Color(0xFFE07B24),
        bannerTitle: Color(0xFF5A2600),
        bannerBody: Color(0xFF5C3A2E),
        badgeFill: Color(0xFF3A1F4D),
        badgeInk: Color(0xFFFFC48A),
      ),
      'Halloween playlist',
      'Spooky stories, history and costumes',
    ),
  };

  /// A built-in pack shown now (debug/preview `?theme=` override).
  static SeasonalPack? preview(String id, DateTime now) =>
      builtIn(id)?.copyWith(startsAt: now.subtract(const Duration(days: 1)), endsAt: now.add(const Duration(days: 1)), forced: true);
}
