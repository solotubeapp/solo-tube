import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/static_repository.dart' show normalizeWord;
import '../../models/models.dart';
import '../../theme/colors.dart';
import '../player/subtitle_band.dart' show tokenize, WordToken;
import 'clip_logic.dart';

/// Whether a word of a subtitle line is one the learner saved (matched on the saved
/// surface form or lemma, ignoring case, punctuation, a possessive or a plural "s").
bool isSavedWord(String word, Set<String> saved) {
  if (saved.isEmpty || word.isEmpty) return false;
  final w = normalizeWord(word);
  if (saved.contains(w)) return true;
  if (w.length > 3 && w.endsWith('s') && saved.contains(w.substring(0, w.length - 1))) return true;
  return false;
}

/// Lower-case forms and lemmas of the saved words.
Set<String> savedWordKeys(List<SavedWord> words) => {
  for (final w in words) ...[normalizeWord(w.word), normalizeWord(w.entry.lemma)],
}..remove('');

/// The clip's lines around the playing one: previous (dim), current English (large,
/// tappable words, saved words dotted-underlined), current Vietnamese (gold, smaller),
/// next (dim). Rebuilds only when the line changes, so a tap is never lost to a rebuild.
class ClipLines extends StatefulWidget {
  const ClipLines({
    super.key,
    required this.window,
    required this.position,
    required this.showEn,
    required this.showTr,
    required this.savedWords,
    required this.onWord,
    this.highlight,
  });

  final ClipWindow window;
  final ValueListenable<double> position;
  final bool showEn, showTr;
  final Set<String> savedWords;

  /// A tapped word, its cue, and its index in [tokenize] of the cue's line.
  final void Function(String word, Cue cue, int wordIndex) onWord;
  final String? highlight;

  @override
  State<ClipLines> createState() => _ClipLinesState();
}

class _ClipLinesState extends State<ClipLines> {
  final _recognizers = <TapGestureRecognizer>[];
  int _index = -1;

  @override
  void initState() {
    super.initState();
    _index = widget.window.indexAt(widget.position.value);
    widget.position.addListener(_onPosition);
  }

  @override
  void didUpdateWidget(ClipLines old) {
    super.didUpdateWidget(old);
    if (old.position != widget.position) {
      old.position.removeListener(_onPosition);
      widget.position.addListener(_onPosition);
    }
    _index = widget.window.indexAt(widget.position.value);
  }

  void _onPosition() {
    final i = widget.window.indexAt(widget.position.value);
    if (i != _index) setState(() => _index = i);
  }

  void _clear() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    widget.position.removeListener(_onPosition);
    _clear();
    super.dispose();
  }

  static const _dim = TextStyle(fontSize: 14, height: 1.4, color: Color(0x66FFFFFF));

  @override
  Widget build(BuildContext context) {
    _clear();
    final w = widget.window;
    if (_index < 0 || w.isEmpty) return const SizedBox.shrink();
    final cue = w.cues[_index];
    final prev = _index > 0 ? w.cues[_index - 1] : null;
    final next = _index + 1 < w.cues.length ? w.cues[_index + 1] : null;
    final showEn = widget.showEn && cue.en.isNotEmpty;
    final showTr = widget.showTr && cue.tr.isNotEmpty;
    String line(Cue c) => widget.showEn || c.tr.isEmpty ? c.en : c.tr;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (prev != null) ...[Text(line(prev), style: _dim, key: const ValueKey('clip-prev')), const SizedBox(height: 14)],
        if (showEn)
          Text.rich(
            TextSpan(
              children: [
                for (final (i, t) in tokenize(cue.en).indexed) ...[if (t.start > 0) const TextSpan(text: ' '), _word(t, i, cue)],
              ],
            ),
            key: const ValueKey('clip-en'),
            style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w700, height: 1.35, color: Colors.white, fontFamily: 'Inter'),
          ),
        if (showEn && showTr) const SizedBox(height: 6),
        if (showTr)
          Text(
            cue.tr,
            key: const ValueKey('clip-tr'),
            style: const TextStyle(fontSize: 17, height: 1.4, color: StColors.gold),
          ),
        if (next != null) ...[const SizedBox(height: 14), Text(line(next), style: _dim, key: const ValueKey('clip-next'))],
      ],
    );
  }

  InlineSpan _word(WordToken t, int index, Cue cue) {
    if (t.word.isEmpty) return TextSpan(text: t.text);
    final i = t.text.indexOf(t.word);
    final before = i > 0 ? t.text.substring(0, i) : '';
    final after = t.text.substring(i + t.word.length);
    final hl = widget.highlight != null && t.word.toLowerCase() == widget.highlight!.toLowerCase();
    final saved = isSavedWord(t.word, widget.savedWords);
    return TextSpan(
      children: [
        if (before.isNotEmpty) TextSpan(text: before),
        if (hl)
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              decoration: BoxDecoration(color: StColors.text, borderRadius: BorderRadius.circular(3)),
              child: Text(
                t.word,
                style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w700, height: 1.35, color: StColors.bg),
              ),
            ),
          )
        else
          TextSpan(
            text: t.word,
            style: saved
                ? const TextStyle(
                    decoration: TextDecoration.underline,
                    decorationStyle: TextDecorationStyle.dotted,
                    decorationColor: Color(0x8CFFFFFF),
                    decorationThickness: 2,
                  )
                : null,
            recognizer: (TapGestureRecognizer()..onTap = () => widget.onWord(t.word, cue, index))..also(_recognizers.add),
            mouseCursor: SystemMouseCursors.click,
          ),
        if (after.isNotEmpty) TextSpan(text: after),
      ],
    );
  }
}

extension _Also<T> on T {
  void also(void Function(T) f) => f(this);
}

/// Thin clip progress bar under the video (white on 20% white).
class ClipProgressBar extends StatelessWidget {
  const ClipProgressBar({super.key, required this.window, required this.position});
  final ClipWindow window;
  final ValueListenable<double> position;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 3,
    child: ValueListenableBuilder<double>(
      valueListenable: position,
      builder: (context, t, _) => Stack(
        children: [
          const Positioned.fill(child: ColoredBox(color: Color(0x33FFFFFF))),
          FractionallySizedBox(
            widthFactor: window.progress(t),
            heightFactor: 1,
            child: const ColoredBox(color: Colors.white),
          ),
        ],
      ),
    ),
  );
}
