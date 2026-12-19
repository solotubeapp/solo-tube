import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'back_trap.dart';
import 'browser_history.dart';

/// On the web, the browser's Back (Safari's edge swipe, Android Chrome's Back)
/// closes the bottom sheet, dialog or full-screen overlay on top first, like the
/// system Back does in the native apps (QA round 4 #3).
///
/// Sheets, dialogs and screens pushed with `Navigator.push` (the share card, the
/// Premium screen opened from a limit) are pageless routes: the router doesn't know
/// them, so a browser Back would change the page underneath and leave them open.
/// This observer arms a [BackTrap] for each one while it is open.
///
/// Install one per navigator (the router's root navigator and each shell branch).
class PagelessRouteBackTrap extends NavigatorObserver {
  PagelessRouteBackTrap({BrowserHistory? history}) : _history = history ?? BrowserHistory.platform();

  final BrowserHistory? _history;
  final _traps = <Route<dynamic>, BackTrap>{};

  /// Pageless modal routes (the router's own pages carry a [Page] as settings).
  static bool covers(Route<dynamic> route) => route is ModalRoute && route.settings is! Page;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_history == null || !covers(route)) return;
    final trap = BackTrap(_history);
    _traps[route] = trap;
    _arm(route, trap);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _closed(route);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => _closed(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (oldRoute != null) _closed(oldRoute);
    if (newRoute != null) didPush(newRoute, null);
  }

  void _arm(Route<dynamic> route, BackTrap trap) {
    trap.arm(() {
      final nav = route.navigator;
      if (nav == null || !route.isActive) {
        // Closed in the app, its entry not dropped yet: this Back (the app's own
        // navigation, or the user's) is for the page underneath.
        trap.passThrough();
        return;
      }
      if (route.isCurrent) {
        // maybePop: a sheet that must not close yet (an action running, PopScope)
        // refuses, and maybePop still answers true then; the Back was used up, so
        // arm again for the next one while the route stays open.
        nav.maybePop().then((_) {
          if (route.isActive && _traps[route] == trap) _arm(route, trap);
        });
      } else {
        nav.removeRoute(route);
      }
    });
  }

  void _closed(Route<dynamic> route) {
    final trap = _traps.remove(route);
    if (trap == null) return;
    if (!trap.armed) {
      trap.dispose(); // closed by the browser's Back: its entry is already gone
      return;
    }
    // Closed in the app (a tap outside, Close, an action). Drop the extra entry once
    // the frame that follows has settled, unless the app went to another page
    // meanwhile (going back now would undo that navigation).
    final h = _history!;
    final before = h.location;
    _afterFrames(() {
      trap.close(onlyIf: () => h.location == before);
    });
  }

  static void _afterFrames(VoidCallback f) {
    final b = SchedulerBinding.instance;
    b.endOfFrame.then((_) => b.endOfFrame).then((_) => f());
  }
}
