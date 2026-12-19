import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'browser_host.dart';

/// The shortest side of the screen the app runs on, in logical (CSS) pixels, or
/// null when it isn't known. A window (an iPad in Stage Manager or split view, a
/// phone held sideways, a resized window) can be much smaller than its screen.
/// The web asks the browser for its screen; native apps read the display.
double? screenShortestSide(BuildContext context) {
  final host = BrowserHost.instance;
  if (host != null) {
    try {
      final s = host.screenSize;
      final side = math.min(s.width, s.height);
      return side > 0 ? side : null;
    } catch (_) {
      return null;
    }
  }
  final display = View.maybeOf(context)?.display;
  if (display == null || display.devicePixelRatio <= 0) return null;
  final side = display.size.shortestSide / display.devicePixelRatio;
  return side > 0 ? side : null;
}
