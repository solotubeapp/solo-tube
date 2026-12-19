import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'touch_area.dart';

/// The controls on screen a screen reader frames, or a finger can tap, smaller
/// than [minTouch] (44 pt iOS, 48 dp Android) either way: "label WxH".
///
/// This is what QA measures (the accessibility tree), so a control drawn small
/// must still have a full-size node. Nodes cut by a scrolling list's edge (half
/// scrolled out of view) are left out: they are whole once scrolled in; so is a
/// control inside a full-size tappable row (a SwitchListTile's switch). Pass
/// [ignore] for labels allowed to be smaller (a text link inside a sentence).
List<String> smallTargets(WidgetTester t, {Set<String> ignore = const {}, double? min}) {
  final need = (min ?? minTouch) - 0.5;
  final out = <String>[];
  final owner = t.binding.rootPipelineOwner;
  SemanticsNode? root;
  void find(PipelineOwner o) {
    root ??= o.semanticsOwner?.rootSemanticsNode;
    o.visitChildren(find);
  }

  find(owner);
  final dpr = t.view.devicePixelRatio;
  void walk(SemanticsNode n, Matrix4 m, bool inTappable) {
    final tr = n.transform == null ? m : (m.clone()..multiply(n.transform!));
    final d = n.getSemanticsData();
    final tappable = !n.isInvisible && !d.flagsCollection.isHidden && d.hasAction(SemanticsAction.tap);
    if (tappable && !inTappable) {
      final r = MatrixUtils.transformRect(tr, n.rect);
      final clip = n.parentPaintClipRect == null ? null : MatrixUtils.transformRect(m, n.parentPaintClipRect!);
      bool cut(double a, double b) => (a - b).abs() < 1;
      final clipped = clip != null && (cut(r.top, clip.top) || cut(r.bottom, clip.bottom) || cut(r.left, clip.left) || cut(r.right, clip.right));
      final w = r.width / dpr, h = r.height / dpr;
      final label = d.label.replaceAll('\n', ' ');
      if (!clipped && (w < need || h < need) && !ignore.contains(label)) out.add('"$label" ${w.toStringAsFixed(0)}x${h.toStringAsFixed(0)}');
    }
    n.visitChildren((c) {
      walk(c, tr, inTappable || tappable);
      return true;
    });
  }

  if (root != null) walk(root!, Matrix4.identity(), false);
  return out;
}
