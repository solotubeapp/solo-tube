import 'package:flutter/widgets.dart';

/// The shortest side of the screen the app runs on, in logical pixels, or null when
/// it isn't known. Native apps read the display; a window (split screen, a resized
/// window) can be much smaller than its screen.
double? screenShortestSide(BuildContext context) {
  final display = View.maybeOf(context)?.display;
  if (display == null || display.devicePixelRatio <= 0) return null;
  final side = display.size.shortestSide / display.devicePixelRatio;
  return side > 0 ? side : null;
}
