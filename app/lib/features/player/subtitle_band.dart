import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/colors.dart';

/// A word inside a subtitle line that can be tapped.
class WordToken {
  const WordToken(this.text, this.word, this.start);
  final String text; // as displayed, with punctuation
  final String word; // letters only ('' for pure punctuation)
  final int start;
}

final _wordRe = RegExp(r"[\p{L}\p{N}]+(?:['’\-][\p{L}\p{N}]+)*", unicode: true);
final _letterRe = RegExp(r'\p{L}', unicode: true);

List<WordToken> tokenize(String line) {
  final out = <WordToken>[];
  var pos = 0;
  for (final part in line.split(' ')) {
    final w = _wordRe.firstMatch(part)?.group(0) ?? '';
    // Numbers ("5", "120", "2026") have no dictionary entry: not tappable.
    out.add(WordToken(part, _letterRe.hasMatch(w) ? w : '', pos));
    pos += part.length + 1;
  }
  return out;
}

/// English line (tappable words) over the native line. The native line is smaller,
/// regular weight and gold, as approved in the design review.
class BilingualLine extends StatefulWidget {
  const BilingualLine({
    super.key,
    required this.en,
    required this.tr,
    required this.showEn,
    required this.showTr,
    this.onWord,
    this.highlight,
    this.scale = 1.0,
    this.center = true,
    this.overlay = false,
  });

  final String en, tr;
  final bool showEn, showTr, center, overlay;
  final void Function(String word, String line)? onWord;
  final String? highlight; // word to highlight (open lookup)
  final double scale;

  @override
  State<BilingualLine> createState() => _BilingualLineState();
}

class _BilingualLineState extends State<BilingualLine> {
  final _recognizers = <TapGestureRecognizer>[];

  void _clear() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  String get en => widget.en;
  String get tr => widget.tr;
  bool get showEn => widget.showEn;
  bool get showTr => widget.showTr;
  bool get center => widget.center;
  bool get overlay => widget.overlay;
  double get scale => widget.scale;
  String? get highlight => widget.highlight;
  void Function(String word, String line)? get onWord => widget.onWord;

  // The tappable words are built once per line and kept across rebuilds: the
  // player rebuilds this widget on every position tick, and a recognizer
  // disposed between a finger's down and up would drop the tap.
  Object? _spanKey;
  InlineSpan? _enSpan;

  InlineSpan _enLine() {
    final key = (en, highlight, scale, onWord != null);
    if (_enSpan != null && key == _spanKey) return _enSpan!;
    _clear();
    _spanKey = key;
    return _enSpan = TextSpan(
      children: [
        for (final t in tokenize(en)) ...[
          if (t.start > 0) const TextSpan(text: ' '),
          if (t.word.isEmpty || onWord == null)
            TextSpan(text: t.text)
          else
            _wordSpan(t, highlight != null && t.word.toLowerCase() == highlight!.toLowerCase()),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final enStyle = TextStyle(
      fontSize: 16 * scale,
      fontWeight: FontWeight.w700,
      height: 1.35,
      color: Colors.white,
      fontFamily: 'Inter',
    );
    final trStyle = TextStyle(
      fontSize: 14 * scale,
      fontWeight: FontWeight.w400,
      height: 1.35,
      color: StColors.gold,
      fontFamily: 'Inter',
    );
    final align = center ? TextAlign.center : TextAlign.start;
    final children = <Widget>[
      if (showEn && en.isNotEmpty) Text.rich(_enLine(), textAlign: align, style: enStyle),
      if (showTr && tr.isNotEmpty) ...[
        if (showEn && en.isNotEmpty) SizedBox(height: 3 * scale),
        Text(tr, textAlign: align, style: trStyle),
      ],
    ];
    if (children.isEmpty) return const SizedBox.shrink();
    final col = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: center ? CrossAxisAlignment.center : CrossAxisAlignment.start,
      children: children,
    );
    if (!overlay) return col;
    return DecoratedBox(
      decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.62), borderRadius: BorderRadius.circular(6)),
      child: Padding(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5), child: col),
    );
  }

  InlineSpan _wordSpan(WordToken t, bool hl) {
    final word = t.word;
    final line = en;
    final i = t.text.indexOf(t.word);
    final before = i > 0 ? t.text.substring(0, i) : '';
    final after = t.text.substring(i + t.word.length);
    return TextSpan(
      children: [
        if (before.isNotEmpty) TextSpan(text: before),
        hl
            ? WidgetSpan(
                alignment: PlaceholderAlignment.baseline,
                baseline: TextBaseline.alphabetic,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  decoration: BoxDecoration(color: StColors.text, borderRadius: BorderRadius.circular(3)),
                  child: Text(
                    t.word,
                    style: TextStyle(
                      fontSize: 16 * scale,
                      fontWeight: FontWeight.w700,
                      color: StColors.bg,
                      height: 1.35,
                    ),
                  ),
                ),
              )
            : TextSpan(
                text: t.word,
                recognizer: (TapGestureRecognizer()..onTap = () => widget.onWord?.call(word, line)).also(
                  _recognizers.add,
                ),
                mouseCursor: SystemMouseCursors.click,
              ),
        if (after.isNotEmpty) TextSpan(text: after),
      ],
    );
  }
}

extension _Also<T> on T {
  T also(void Function(T) f) {
    f(this);
    return this;
  }
}
