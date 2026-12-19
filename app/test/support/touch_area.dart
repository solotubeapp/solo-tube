import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';

/// The smallest touch area the app gives a control on the platform under test:
/// 44 pt on iOS, 48 dp on Android (as minTapTarget).
double get minTouch => defaultTargetPlatform == TargetPlatform.android ? 48 : 44;

/// The two phone platforms, for testWidgets(variant:).
final phones = TargetPlatformVariant(const {TargetPlatform.android, TargetPlatform.iOS});

/// Whether a touch at [at] reaches [target].
bool touches(WidgetTester t, Finder target, Offset at) {
  final result = HitTestResult();
  t.binding.hitTestInView(result, at, t.view.viewId);
  final ro = t.renderObject(target);
  return result.path.any((e) => e.target == ro);
}

/// A touch anywhere in a [minTouch] square (or band, unless [wide]) around the
/// center of [visual] reaches [target], whatever size [visual] is drawn.
void expectTouchArea(WidgetTester t, Finder visual, Finder target, {bool wide = false, String reason = ''}) {
  final c = t.getRect(visual).center;
  final r = minTouch / 2 - 0.5;
  for (final d in [
    Offset(0, -r),
    Offset(0, r),
    if (wide) ...[Offset(-r, 0), Offset(r, 0)],
  ]) {
    expect(touches(t, target, c + d), isTrue, reason: '$reason: a touch at $d from the center');
  }
}
