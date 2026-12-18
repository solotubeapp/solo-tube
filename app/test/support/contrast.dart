import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// WCAG contrast ratio of two opaque colors (1..21).
double contrastRatio(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

/// The first opaque fill painted behind [o]: a Material, ColoredBox or BoxDecoration
/// colour of an ancestor render object. Null when the text sits on an image or
/// nothing we can read (those are skipped).
Color? backgroundOf(RenderObject o) {
  for (RenderObject? r = o.parent; r != null; r = r.parent) {
    Color? c;
    if (r is RenderPhysicalModel) c = r.color;
    if (r is RenderPhysicalShape) c = r.color;
    if (r is RenderDecoratedBox && r.decoration is BoxDecoration) {
      final d = r.decoration as BoxDecoration;
      if (d.image != null || d.gradient != null) return null;
      c = d.color;
    }
    if (r.runtimeType.toString() == '_RenderColoredBox') c = (r as dynamic).color as Color;
    if (r is RenderImage) return null;
    if (c != null && c.a > 0) {
      // A see-through fill: blend it over what is behind it.
      if (c.a < 1) {
        final under = backgroundOf(r);
        return under == null ? null : Color.alphaBlend(c, under);
      }
      return c;
    }
  }
  return null;
}

/// One visible text run whose colour is too close to its background.
class LowContrast {
  LowContrast(this.text, this.fg, this.bg, this.ratio);
  final String text;
  final Color fg, bg;
  final double ratio;
  @override
  String toString() => '"$text" ${_hex(fg)} on ${_hex(bg)} = ${ratio.toStringAsFixed(2)}:1';
  static String _hex(Color c) => '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';
}

/// Every on-screen text run (each span with its own colour) whose contrast with the
/// fill behind it is below [min]. 3:1 is the WCAG floor for large text and UI
/// labels; it catches text that is unreadable or invisible after a theme switch
/// (white on white, #F2D06B on white, ...) without pixel goldens.
List<LowContrast> lowContrastText(WidgetTester tester, {double min = 3}) {
  final out = <LowContrast>[];
  final screen = Offset.zero & tester.view.physicalSize / tester.view.devicePixelRatio;
  for (final e in find.byType(RichText).evaluate()) {
    final ro = e.renderObject;
    if (ro is! RenderParagraph || !ro.attached || !ro.hasSize || ro.size.isEmpty) continue;
    final box = MatrixUtils.transformRect(ro.getTransformTo(null), Offset.zero & ro.size);
    if (!box.overlaps(screen)) continue;
    final bg = backgroundOf(ro);
    if (bg == null) continue;
    void visit(InlineSpan span, Color? inherited) {
      final color = span.style?.color ?? inherited;
      if (span is TextSpan) {
        final t = span.text?.trim() ?? '';
        if (t.isNotEmpty && color != null && color.a > 0) {
          final fg = Color.alphaBlend(color, bg);
          final r = contrastRatio(fg, bg);
          if (r < min) out.add(LowContrast(t, fg, bg, r));
        }
        for (final c in span.children ?? const <InlineSpan>[]) {
          visit(c, color);
        }
      }
    }

    visit(ro.text, null);
  }
  return out;
}
