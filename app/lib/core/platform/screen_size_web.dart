import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

/// The shortest side of the screen the page is shown on, in CSS pixels, or null when
/// the browser doesn't say. A browser window (an iPad in Stage Manager or split view,
/// a phone held sideways) can be much smaller than its screen.
double? screenShortestSide(BuildContext context) {
  try {
    final s = web.window.screen;
    final side = math.min(s.width, s.height).toDouble();
    return side > 0 ? side : null;
  } catch (_) {
    return null;
  }
}
