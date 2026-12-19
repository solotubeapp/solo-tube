import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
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

/// The styles of the current line in [ClipLines] (at subtitle size [scale]).
TextStyle clipEnStyle(double scale) => TextStyle(fontSize: 21 * scale, fontWeight: FontWeight.w700, height: 1.35, color: Colors.white, fontFamily: 'Inter');
TextStyle clipTrStyle(double scale) => TextStyle(fontSize: 17 * scale, height: 1.4, color: StColors.gold, fontFamily: 'Inter');

/// The height the tallest current line of [window] (English, the gap, the
/// translation) takes at [width], so a page can make room for every line of its
/// clip up front and never cut one off (QA round 4 #1). Before the subtitles load
/// it assumes two lines of each language.
double clipCaptionHeight(ClipWindow window, {required double width, required double scale, required TextScaler scaler, bool showEn = true, bool showTr = true}) {
  double measure(String text, TextStyle style) {
    final tp = TextPainter(text: TextSpan(text: text, style: style), textDirection: TextDirection.ltr, textScaler: scaler)..layout(maxWidth: width);
    final h = tp.height;
    tp.dispose();
    return h;
  }

  final enLine = scaler.scale(21 * scale) * 1.35, trLine = scaler.scale(17 * scale) * 1.4;
  if (window.isEmpty) return (showEn ? 2 * enLine : 0) + (showEn && showTr ? 6 * scale : 0) + (showTr ? 2 * trLine : 0);
  var tallest = 0.0;
  for (final c in window.cues) {
    final en = showEn && c.en.isNotEmpty ? measure(c.en, clipEnStyle(scale)) : 0.0;
    final tr = showTr && c.tr.isNotEmpty ? measure(c.tr, clipTrStyle(scale)) : 0.0;
    final h = en + tr + (en > 0 && tr > 0 ? 6 * scale : 0);
    if (h > tallest) tallest = h;
  }
  return tallest;
}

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
    this.scale = 1.0,
  });

  final ClipWindow window;
  final ValueListenable<double> position;
  final bool showEn, showTr;
  final Set<String> savedWords;

  /// A tapped word, its cue, and its index in [tokenize] of the cue's line.
  final void Function(String word, Cue cue, int wordIndex) onWord;
  final String? highlight;

  /// The learner's subtitle size (Profile: S / M / L).
  final double scale;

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

  @override
  Widget build(BuildContext context) {
    _clear();
    final w = widget.window;
    if (_index < 0 || w.isEmpty) return const SizedBox.shrink();
    final scale = widget.scale;
    final dim = TextStyle(fontSize: 14 * scale, height: 1.4, color: const Color(0x66FFFFFF));
    final cue = w.cues[_index];
    final prev = _index > 0 ? w.cues[_index - 1] : null;
    final next = _index + 1 < w.cues.length ? w.cues[_index + 1] : null;
    final showEn = widget.showEn && cue.en.isNotEmpty;
    final showTr = widget.showTr && cue.tr.isNotEmpty;
    if (!widget.showEn && !widget.showTr) {
      // Both languages off: no subtitles at all (not even the dim context lines).
      return Text(
        'Subtitles are off. Turn on EN or VI to read along.',
        key: const ValueKey('clip-subs-off'),
        style: TextStyle(fontSize: 14, height: 1.4, color: StColors.muted.withValues(alpha: 0.8)),
      );
    }
    // The context lines follow the language that is on (English first).
    String line(Cue c) => widget.showEn || c.tr.isEmpty ? c.en : c.tr;
    final current = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showEn)
          // The words are links of their own (tap: the word sheet); the whole line is
          // also read, as the translation is (QA round 8 Android: a screen reader
          // heard the Vietnamese line but only single English words).
          Semantics(
            container: true,
            label: cue.en,
            child: Text.rich(
              TextSpan(
                children: [
                  for (final (i, t) in tokenize(cue.en).indexed) ...[if (t.start > 0) const TextSpan(text: ' '), _word(t, i, cue)],
                ],
              ),
              key: const ValueKey('clip-en'),
              style: clipEnStyle(scale),
            ),
          ),
        if (showEn && showTr) SizedBox(height: 6 * scale),
        if (showTr)
          Text(
            cue.tr,
            key: const ValueKey('clip-tr'),
            style: clipTrStyle(scale),
          ),
      ],
    );
    // The dim lines are context: when the current line wraps and space runs out,
    // the previous line goes first, then the next one, never half-cut.
    return FitColumn(
      children: [
        if (prev != null)
          FitChild(
            optional: 1,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Text(line(prev), style: dim, key: const ValueKey('clip-prev')),
            ),
          ),
        FitChild(child: current),
        if (next != null)
          FitChild(
            optional: 2,
            child: Padding(
              padding: const EdgeInsets.only(top: 14),
              child: Text(line(next), style: dim, key: const ValueKey('clip-next')),
            ),
          ),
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
                style: TextStyle(fontSize: 21 * widget.scale, fontWeight: FontWeight.w700, height: 1.35, color: StColors.bg),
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

/// A child of [FitColumn]. While the column does not fit its height, optional
/// children are left out in the order of [optional] (1 first, then 2...); 0 means
/// always shown.
class FitChild extends ParentDataWidget<_FitParentData> {
  const FitChild({super.key, this.optional = 0, required super.child});
  final int optional;

  @override
  void applyParentData(RenderObject renderObject) {
    final data = renderObject.parentData! as _FitParentData;
    if (data.optional != optional) {
      data.optional = optional;
      renderObject.parent?.markNeedsLayout();
    }
  }

  @override
  Type get debugTypicalAncestorWidgetClass => FitColumn;
}

/// A top-aligned column that leaves out its optional children (see [FitChild])
/// when they would not fit the available height, instead of clipping them. A
/// left-out child is not painted, hit or read by screen readers.
class FitColumn extends MultiChildRenderObjectWidget {
  const FitColumn({super.key, required super.children});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderFitColumn();
}

class _FitParentData extends ContainerBoxParentData<RenderBox> {
  int optional = 0;
  bool shown = true;
}

class _RenderFitColumn extends RenderBox
    with ContainerRenderObjectMixin<RenderBox, _FitParentData>, RenderBoxContainerDefaultsMixin<RenderBox, _FitParentData> {
  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _FitParentData) child.parentData = _FitParentData();
  }

  List<RenderBox> get _children {
    final out = <RenderBox>[];
    var c = firstChild;
    while (c != null) {
      out.add(c);
      c = childAfter(c);
    }
    return out;
  }

  @override
  void performLayout() {
    final children = _children;
    final inner = BoxConstraints(maxWidth: constraints.maxWidth);
    final before = [for (final c in children) (c.parentData! as _FitParentData).shown];
    var total = 0.0;
    for (final c in children) {
      c.layout(inner, parentUsesSize: true);
      (c.parentData! as _FitParentData).shown = true;
      total += c.size.height;
    }
    final optional = [
      for (final c in children)
        if ((c.parentData! as _FitParentData).optional > 0) c,
    ]..sort((a, b) => (a.parentData! as _FitParentData).optional.compareTo((b.parentData! as _FitParentData).optional));
    for (final c in optional) {
      if (total <= constraints.maxHeight) break;
      (c.parentData! as _FitParentData).shown = false;
      total -= c.size.height;
    }
    var y = 0.0, width = 0.0;
    for (final c in children) {
      final data = c.parentData! as _FitParentData;
      data.offset = Offset(0, y);
      if (!data.shown) continue;
      y += c.size.height;
      if (c.size.width > width) width = c.size.width;
    }
    size = constraints.constrain(Size(width, y));
    for (var i = 0; i < children.length; i++) {
      if ((children[i].parentData! as _FitParentData).shown != before[i]) {
        markNeedsSemanticsUpdate(); // a line came or went: screen readers follow
        break;
      }
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    for (final c in _children) {
      final data = c.parentData! as _FitParentData;
      if (data.shown) context.paintChild(c, data.offset + offset);
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    for (final c in _children.reversed) {
      final data = c.parentData! as _FitParentData;
      if (!data.shown) continue;
      final hit = result.addWithPaintOffset(
        offset: data.offset,
        position: position,
        hitTest: (r, p) => c.hitTest(r, position: p),
      );
      if (hit) return true;
    }
    return false;
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    for (final c in _children) {
      if ((c.parentData! as _FitParentData).shown) visitor(c);
    }
  }

  @override
  double computeMinIntrinsicHeight(double width) => _children.fold(0.0, (h, c) => h + c.getMinIntrinsicHeight(width));

  @override
  double computeMaxIntrinsicHeight(double width) => _children.fold(0.0, (h, c) => h + c.getMaxIntrinsicHeight(width));

  @override
  double computeMinIntrinsicWidth(double height) => _children.fold(0.0, (w, c) => w > c.getMinIntrinsicWidth(height) ? w : c.getMinIntrinsicWidth(height));

  @override
  double computeMaxIntrinsicWidth(double height) => _children.fold(0.0, (w, c) => w > c.getMaxIntrinsicWidth(height) ? w : c.getMaxIntrinsicWidth(height));

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) => defaultComputeDistanceToFirstActualBaseline(baseline);
}
