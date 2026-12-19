import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../core/site_links.dart';
import '../l10n/onboarding_strings.dart';
import '../theme/colors.dart';
import 'tap_target.dart';

/// "By continuing you agree to our Terms and Privacy Policy.", with both names
/// opening the page on the public site.
///
/// The sentence is laid out as plain text, so it reads and wraps like any other
/// line (QA round 7 iPhone L5: inline full-size targets set the line height and
/// padded the words, which left odd gaps and pushed "Privacy Policy." down to a
/// line of its own). Each name gets an invisible full-size touch target
/// ([minTapTarget] each way, QA round 6: they were 38x19 and 85x19) laid over its
/// words, and is its own link for VoiceOver / TalkBack (QA round 4 #13). The line
/// keeps room above and below for those targets.
class LegalConsentLine extends StatelessWidget {
  const LegalConsentLine({
    super.key,
    this.prefix = 'By continuing you agree to our',
    this.terms = 'Terms',
    this.and = 'and',
    this.privacy = 'Privacy Policy',
    this.linkHint = 'Opens in the browser',
  });

  /// The line in [s]'s language (sign-in during onboarding).
  LegalConsentLine.of(OnboardingStrings s, {Key? key})
    : this(key: key, prefix: s.legalPrefix, terms: s.legalTerms, and: s.legalAnd, privacy: s.legalPrivacy, linkHint: s.opensInBrowser);

  final String prefix, terms, and, privacy, linkHint;

  static const _fontSize = 12.0, _lineHeight = 1.6;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final base = DefaultTextStyle.of(context).style.merge(TextStyle(fontSize: _fontSize, height: _lineHeight, color: p.muted));
    final linkStyle = base.copyWith(color: p.text2, fontWeight: FontWeight.w600, decoration: TextDecoration.underline, decorationColor: p.muted);
    final links = [(terms, SitePages.terms), (privacy, SitePages.privacy)];
    final scaler = MediaQuery.textScalerOf(context);
    final min = minTapTarget(context);
    final ranges = <TextRange>[];
    var at = prefix.length + 1;
    for (final (name, _) in links) {
      ranges.add(TextRange(start: at, end: at + name.length));
      at += name.length + ' $and '.length;
    }
    return _LinkAreas(
      ranges: ranges,
      minSize: min,
      room: math.max(0.0, (min - scaler.scale(_fontSize) * _lineHeight) / 2).ceilToDouble(),
      children: [
        RichText(
          key: const ValueKey('legal-text'),
          textAlign: TextAlign.center,
          textScaler: scaler,
          textHeightBehavior: DefaultTextHeightBehavior.maybeOf(context),
          text: TextSpan(
            style: base,
            children: [
              TextSpan(text: '$prefix '),
              TextSpan(text: links[0].$1, style: linkStyle),
              TextSpan(text: ' $and '),
              TextSpan(text: links[1].$1, style: linkStyle),
              const TextSpan(text: '.'),
            ],
          ),
        ),
        for (final (name, page) in links)
          Semantics(
            key: ValueKey('legal-$page'),
            container: true,
            link: true,
            label: name,
            hint: linkHint,
            onTap: () => openSite(page),
            excludeSemantics: true,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => openSite(page), child: const SizedBox.expand()),
            ),
          ),
      ],
    );
  }
}

/// Lays out its first child (the sentence, a [RichText]) with [room] above and
/// below, and each next child over the words of the matching [ranges]: centered on
/// them, at least [minSize] each way, inside the line's width.
class _LinkAreas extends MultiChildRenderObjectWidget {
  const _LinkAreas({required this.ranges, required this.minSize, required this.room, required super.children});

  final List<TextRange> ranges;
  final double minSize, room;

  @override
  _RenderLinkAreas createRenderObject(BuildContext context) => _RenderLinkAreas(ranges, minSize, room);

  @override
  void updateRenderObject(BuildContext context, _RenderLinkAreas r) => r
    ..ranges = ranges
    ..minSize = minSize
    ..room = room;
}

class _AreaParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderLinkAreas extends RenderBox
    with ContainerRenderObjectMixin<RenderBox, _AreaParentData>, RenderBoxContainerDefaultsMixin<RenderBox, _AreaParentData> {
  _RenderLinkAreas(this._ranges, this._minSize, this._room);

  List<TextRange> _ranges;
  set ranges(List<TextRange> v) {
    if (listEquals(v, _ranges)) return;
    _ranges = v;
    markNeedsLayout();
  }

  double _minSize;
  set minSize(double v) {
    if (v == _minSize) return;
    _minSize = v;
    markNeedsLayout();
  }

  double _room;
  set room(double v) {
    if (v == _room) return;
    _room = v;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _AreaParentData) child.parentData = _AreaParentData();
  }

  RenderParagraph get _text => firstChild! as RenderParagraph;

  @override
  double computeMinIntrinsicWidth(double height) => _text.getMinIntrinsicWidth(height);

  @override
  double computeMaxIntrinsicWidth(double height) => _text.getMaxIntrinsicWidth(height);

  @override
  double computeMinIntrinsicHeight(double width) => _text.getMinIntrinsicHeight(width) + 2 * _room;

  @override
  double computeMaxIntrinsicHeight(double width) => _text.getMaxIntrinsicHeight(width) + 2 * _room;

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final text = _text.getDryLayout(BoxConstraints(maxWidth: constraints.maxWidth));
    return constraints.constrain(Size(text.width, text.height + 2 * _room));
  }

  @override
  void performLayout() {
    final text = _text..layout(BoxConstraints(maxWidth: constraints.maxWidth), parentUsesSize: true);
    size = constraints.constrain(Size(text.size.width, text.size.height + 2 * _room));
    final textOffset = Offset((size.width - text.size.width) / 2, _room);
    (text.parentData! as _AreaParentData).offset = textOffset;
    var child = childAfter(text);
    for (final range in _ranges) {
      if (child == null) break;
      final word = _wordRect(text, range).shift(textOffset);
      final w = math.min(size.width, math.max(_minSize, word.width));
      final h = math.max(_minSize, word.height);
      child.layout(BoxConstraints.tight(Size(w, h)));
      (child.parentData! as _AreaParentData).offset = Offset((word.center.dx - w / 2).clamp(0.0, size.width - w), word.center.dy - h / 2);
      child = childAfter(child);
    }
  }

  /// The words of [range]; when they wrap, the longer of their pieces.
  static Rect _wordRect(RenderParagraph text, TextRange range) {
    final boxes = text.getBoxesForSelection(TextSelection(baseOffset: range.start, extentOffset: range.end));
    if (boxes.isEmpty) return Rect.zero;
    return boxes.map((b) => b.toRect()).reduce((a, b) => b.width > a.width ? b : a);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) => defaultHitTestChildren(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) => defaultPaint(context, offset);
}
