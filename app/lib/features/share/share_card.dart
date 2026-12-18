import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../models/clip.dart';
import '../../models/growth.dart';
import '../../theme/colors.dart';
import '../../theme/seasonal.dart';
import '../../theme/seasonal_art.dart';
import '../seasonal/seasonal_controller.dart';
import '../../widgets/common.dart';
import '../../widgets/logo.dart';

/// Colours of a share card. [dark] and [light] are the standard looks; seasonal
/// themes (Tết, Noel, ...) supply their own through [seasonalShareCardThemeProvider].
/// The logo is drawn as it is on every theme (never recoloured).
class ShareCardTheme {
  const ShareCardTheme({
    required this.brightness,
    required this.background,
    required this.text,
    required this.muted,
    required this.native,
    required this.accent,
    required this.placeholder,
    this.decoration,
    this.badge,
  });

  final Brightness brightness;
  final Gradient background;
  final Color text, muted, native, accent;

  /// Behind a thumbnail that is loading or missing.
  final Color placeholder;

  /// Painted over the background and under the content (a seasonal pattern). Keep
  /// it still: the card is a picture.
  final WidgetBuilder? decoration;

  /// A short label next to the logo (e.g. "Tết 2027"); null for none.
  final String? badge;

  static const dark = ShareCardTheme(
    brightness: Brightness.dark,
    background: LinearGradient(begin: Alignment(-0.6, -1), end: Alignment(0.6, 1), colors: [Color(0xFF1B3A2A), Color(0xFF141414)], stops: [0, 0.62]),
    text: Color(0xFFFFFFFF),
    muted: Color(0xFFB0B0B0),
    native: StColors.gold,
    accent: StColors.green,
    placeholder: Color(0xFF1F3A4A),
  );

  static const light = ShareCardTheme(
    brightness: Brightness.light,
    background: LinearGradient(begin: Alignment(-0.6, -1), end: Alignment(0.6, 1), colors: [Color(0xFFDDF3E5), Color(0xFFFFFFFF)], stops: [0, 0.62]),
    text: Color(0xFF141414),
    muted: Color(0xFF5F5F5F),
    native: StColors.lGold,
    accent: StColors.lGreen,
    placeholder: Color(0xFFCFE3EC),
  );

  static ShareCardTheme standard(Brightness b) => b == Brightness.dark ? dark : light;

  /// A seasonal pack's look: its banner gradient, title colour as accent and its corner
  /// art (top right, never over the logo). Text colours stay the standard ones.
  static ShareCardTheme seasonal(SeasonalPack pack, Brightness b) {
    final base = standard(b);
    final c = b == Brightness.dark ? pack.dark : pack.light;
    return ShareCardTheme(
      brightness: b,
      background: LinearGradient(begin: const Alignment(-0.6, -1), end: const Alignment(0.6, 1), colors: [c.bannerFrom, c.bannerTo]),
      text: base.text,
      muted: c.bannerBody,
      native: base.native,
      accent: c.bannerTitle,
      placeholder: base.placeholder,
      decoration: (_) => Align(
        alignment: Alignment.topRight,
        child: SizedBox.fromSize(
          size: SeasonalArtPainter.size,
          child: CustomPaint(
            painter: SeasonalArtPainter(packId: pack.id, brightness: b),
          ),
        ),
      ),
      // No badge: the corner art already says which season it is, and they would overlap.
    );
  }
}

/// The seasonal share-card theme for a brightness, or null outside a season (or with
/// seasonal themes turned off): the pack's banner colours and corner art.
final seasonalShareCardThemeProvider = Provider<ShareCardTheme? Function(Brightness)>((ref) {
  final pack = ref.watch(activeSeasonProvider);
  if (pack == null) return (_) => null;
  return (b) => ShareCardTheme.seasonal(pack, b);
});

/// What a share card shows. Each kind knows its link target and share text.
sealed class ShareCardData {
  const ShareCardData();

  ShareTarget get target;

  /// Subject of the system share sheet.
  String get title;

  /// The text shared with the image (the link is added after it).
  String get shareText;

  /// The line above the link on the card.
  String get cta;

  /// Analytics name of the kind.
  String get kind;

  /// The image's file name.
  String get fileName => 'solo-tube-$kind.png';
}

/// One subtitle line of a video (the "story card").
class SentenceCardData extends ShareCardData {
  const SentenceCardData({
    required this.en,
    required this.native,
    required this.videoId,
    required this.cue,
    required this.startSec,
    required this.videoTitle,
    required this.channelTitle,
    this.thumbnailUrl = '',
    this.highlight,
  });

  final String en, native, videoId, videoTitle, channelTitle, thumbnailUrl;
  final int cue;
  final double startSec;

  /// A word of [en] to colour (the word the learner tapped), if any.
  final String? highlight;

  @override
  ShareTarget get target => SentenceShare(videoId, cue: cue, startSec: startSec);
  @override
  String get title => 'A sentence from Solo Tube';
  @override
  String get shareText => '“$en”${native.isEmpty ? '' : '\n$native'}\nLearn English with this video on Solo Tube:';
  @override
  String get cta => 'Learn English with this video';
  @override
  String get kind => 'sentence';
}

class ClipCardData extends ShareCardData {
  const ClipCardData(this.clip, {this.line = '', this.lineNative = ''});
  final Clip clip;

  /// A line spoken in the clip, when known.
  final String line, lineNative;

  @override
  ShareTarget get target => ClipShare(clip.id);
  @override
  String get title => 'A clip on Solo Tube';
  @override
  String get shareText =>
      '${clip.title.isNotEmpty ? clip.title : clip.video.title} · ${clip.channel.title}. Learn English with bilingual subtitles on Solo Tube:';
  @override
  String get cta => 'Watch this clip with subtitles';
  @override
  String get kind => 'clip';
}

class WordCardData extends ShareCardData {
  const WordCardData({
    required this.word,
    required this.meaning,
    this.ipa = '',
    this.pos = '',
    this.example = '',
    this.videoId,
    this.at = 0,
    this.videoTitle = '',
  });
  final String word, meaning, ipa, pos, example, videoTitle;
  final String? videoId;
  final double at;

  @override
  ShareTarget get target => WordShare(word, videoId: videoId, at: at.floor());
  @override
  String get title => 'A word from Solo Tube';
  @override
  String get shareText => '$word — $meaning. Learn English words from real YouTube videos on Solo Tube:';
  @override
  String get cta => videoId != null ? 'Hear it in the video' : 'Learn it on Solo Tube';
  @override
  String get kind => 'word';
}

class StreakCardData extends ShareCardData {
  const StreakCardData({required this.days, this.best = 0, required this.tzOffsetMinutes});
  final int days, best, tzOffsetMinutes;

  @override
  ShareTarget get target => StreakShare(tzOffsetMinutes: tzOffsetMinutes);
  @override
  String get title => 'My Solo Tube streak';
  @override
  String get shareText => days > 0
      ? 'I’m on a $days-day streak learning English with real YouTube videos on Solo Tube!'
      : 'I’m learning English with real YouTube videos on Solo Tube.';
  @override
  String get cta => 'Learn English with me';
  @override
  String get kind => 'streak';
}

/// A 9:16 story card (Instagram / Facebook / Zalo stories). Laid out at
/// [logicalSize] and exported at [pixelRatio] (1080 × 1920 px).
class ShareCard extends StatelessWidget {
  const ShareCard({super.key, required this.data, required this.theme, required this.url});

  static const logicalSize = Size(360, 640);
  static const pixelRatio = 3.0;

  final ShareCardData data;
  final ShareCardTheme theme;

  /// The printed link and QR code; null while it is being made.
  final ShareUrl? url;

  @override
  Widget build(BuildContext context) {
    final t = theme;
    return SizedBox.fromSize(
      size: logicalSize,
      child: DecoratedBox(
        decoration: BoxDecoration(gradient: t.background),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (t.decoration != null) Builder(builder: t.decoration!),
            DefaultTextStyle(
              style: TextStyle(fontFamily: 'Inter', color: t.text, decoration: TextDecoration.none, fontSize: 14, height: 1.3),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(26, 30, 26, 26),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const AppLogo(size: 34),
                        const SizedBox(width: 10),
                        Text(
                          'Solo Tube',
                          style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, letterSpacing: -0.4, color: t.text),
                        ),
                        if (t.badge != null) ...[
                          const Spacer(),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(color: t.accent.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(20)),
                            child: Text(
                              t.badge!,
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: t.accent),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 26),
                    // Long text shrinks the body rather than spilling off the card.
                    Expanded(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: data is StreakCardData ? Alignment.center : Alignment.topLeft,
                        child: SizedBox(
                          width: logicalSize.width - 52,
                          child: switch (data) {
                            final SentenceCardData d => _SentenceBody(d, t),
                            final ClipCardData d => _ClipBody(d, t),
                            final WordCardData d => _WordBody(d, t),
                            final StreakCardData d => _StreakBody(d, t),
                          },
                        ),
                      ),
                    ),
                    const SizedBox(height: 18),
                    _LinkFooter(cta: data.cta, url: url, theme: t),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Thumb extends StatelessWidget {
  const _Thumb({required this.videoId, required this.url, required this.theme});
  final String videoId, url;
  final ShareCardTheme theme;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(14),
    child: AspectRatio(
      aspectRatio: 16 / 9,
      child: ThumbImage(videoId: videoId, url: url, background: theme.placeholder, errorIconColor: theme.muted),
    ),
  );
}

/// [text] with the first whole-word match of [word] in [color].
TextSpan _highlighted(String text, String? word, TextStyle base, Color color) {
  if (word == null || word.isEmpty) return TextSpan(text: text, style: base);
  final m = RegExp('\\b${RegExp.escape(word)}\\b', caseSensitive: false).firstMatch(text);
  if (m == null) return TextSpan(text: text, style: base);
  return TextSpan(
    style: base,
    children: [
      TextSpan(text: text.substring(0, m.start)),
      TextSpan(
        text: text.substring(m.start, m.end),
        style: TextStyle(color: color),
      ),
      TextSpan(text: text.substring(m.end)),
    ],
  );
}

class _SentenceBody extends StatelessWidget {
  const _SentenceBody(this.d, this.t);
  final SentenceCardData d;
  final ShareCardTheme t;

  @override
  Widget build(BuildContext context) {
    final long = d.en.length > 70;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Thumb(videoId: d.videoId, url: d.thumbnailUrl, theme: t),
        const SizedBox(height: 22),
        Text.rich(
          _highlighted('“${d.en}”', d.highlight, TextStyle(fontSize: long ? 23 : 27, fontWeight: FontWeight.w800, height: 1.28, color: t.text), t.accent),
          maxLines: 6,
          overflow: TextOverflow.ellipsis,
        ),
        if (d.native.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            d.native,
            maxLines: 5,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, height: 1.4, color: t.native),
          ),
        ],
        const SizedBox(height: 12),
        Text(
          'From “${d.videoTitle}” · ${d.channelTitle}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 12, color: t.muted, height: 1.4),
        ),
      ],
    );
  }
}

class _ClipBody extends StatelessWidget {
  const _ClipBody(this.d, this.t);
  final ClipCardData d;
  final ShareCardTheme t;

  @override
  Widget build(BuildContext context) {
    final c = d.clip;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Thumb(videoId: c.videoId, url: c.video.thumbnailUrl, theme: t),
        const SizedBox(height: 22),
        Text(
          'CLIP · ${formatDuration(c.duration)}',
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 0.5, color: t.muted),
        ),
        const SizedBox(height: 8),
        Text(
          c.title.isNotEmpty ? c.title : c.video.title,
          maxLines: 4,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, height: 1.28, color: t.text),
        ),
        if (d.line.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            '“${d.line}”',
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, height: 1.4, color: t.text),
          ),
          if (d.lineNative.isNotEmpty)
            Text(
              d.lineNative,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 15, height: 1.4, color: t.native),
            ),
        ],
        const SizedBox(height: 12),
        Text(
          c.channel.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 13, color: t.muted),
        ),
      ],
    );
  }
}

class _WordBody extends StatelessWidget {
  const _WordBody(this.d, this.t);
  final WordCardData d;
  final ShareCardTheme t;

  @override
  Widget build(BuildContext context) {
    final sub = [if (d.ipa.isNotEmpty) d.ipa, if (d.pos.isNotEmpty) d.pos].join(' · ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 24),
        Text(
          'A WORD TO LEARN',
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 0.8, color: t.muted),
        ),
        const SizedBox(height: 10),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            d.word,
            style: TextStyle(fontSize: 56, fontWeight: FontWeight.w800, letterSpacing: -1.5, height: 1.1, color: t.text),
          ),
        ),
        if (sub.isNotEmpty) ...[const SizedBox(height: 6), Text(sub, style: TextStyle(fontSize: 18, color: t.muted))],
        const SizedBox(height: 22),
        Text(
          d.meaning,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 28, fontWeight: FontWeight.w700, height: 1.3, color: t.native),
        ),
        if (d.example.isNotEmpty) ...[
          const SizedBox(height: 24),
          Container(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            decoration: BoxDecoration(
              border: Border(left: BorderSide(color: t.accent, width: 3)),
              color: t.text.withValues(alpha: 0.06),
              borderRadius: const BorderRadius.horizontal(right: Radius.circular(12)),
            ),
            child: Text.rich(
              _highlighted('“${d.example}”', d.word, TextStyle(fontSize: 17, fontWeight: FontWeight.w600, height: 1.4, color: t.text), t.accent),
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
        if (d.videoTitle.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(
            'From “${d.videoTitle}”',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: t.muted, height: 1.4),
          ),
        ],
      ],
    );
  }
}

class _StreakBody extends StatelessWidget {
  const _StreakBody(this.d, this.t);
  final StreakCardData d;
  final ShareCardTheme t;

  @override
  Widget build(BuildContext context) {
    final flame = t.brightness == Brightness.dark ? StColors.gold : const Color(0xFFB7791F);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.local_fire_department_rounded, size: 96, color: flame),
        Text(
          '${d.days}',
          style: TextStyle(fontSize: 112, fontWeight: FontWeight.w800, letterSpacing: -4, height: 1.05, color: t.text),
        ),
        Text(
          'day streak',
          style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700, color: t.text),
        ),
        const SizedBox(height: 14),
        Text(
          'Learning English with real YouTube videos',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 16, height: 1.4, color: t.muted),
        ),
        if (d.best > d.days) ...[
          const SizedBox(height: 8),
          Text(
            'Best: ${d.best} days',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: t.muted),
          ),
        ],
      ],
    );
  }
}

class _LinkFooter extends StatelessWidget {
  const _LinkFooter({required this.cta, required this.url, required this.theme});
  final String cta;
  final ShareUrl? url;
  final ShareCardTheme theme;

  @override
  Widget build(BuildContext context) {
    final u = url;
    return Row(
      children: [
        // Dark modules on white on every theme: scanners need the contrast.
        Container(
          width: 92,
          height: 92,
          padding: const EdgeInsets.all(7),
          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
          child: u == null
              ? const SizedBox.shrink()
              : QrImageView(
                  key: const ValueKey('share-card-qr'),
                  data: u.url,
                  padding: EdgeInsets.zero,
                  backgroundColor: Colors.white,
                  eyeStyle: const QrEyeStyle(eyeShape: QrEyeShape.square, color: Color(0xFF141414)),
                  dataModuleStyle: const QrDataModuleStyle(dataModuleShape: QrDataModuleShape.square, color: Color(0xFF141414)),
                  semanticsLabel: 'QR code: ${u.display}',
                ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(cta, style: TextStyle(fontSize: 13, height: 1.4, color: theme.muted)),
              const SizedBox(height: 2),
              // A short link fits one line; a long fallback link wraps, smaller.
              if (u == null || u.display.length <= 34)
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    u?.display ?? ' ',
                    key: const ValueKey('share-card-link'),
                    maxLines: 1,
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, height: 1.35, color: theme.text),
                  ),
                )
              else
                Text(
                  u.display,
                  key: const ValueKey('share-card-link'),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, height: 1.35, color: theme.text),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
