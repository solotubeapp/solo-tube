import 'package:flutter/foundation.dart';

import 'browser_history.dart';

/// Makes the browser's Back button leave a mode (the player's web fullscreen)
/// instead of the page (review #7).
///
/// [arm] adds a history entry for the same address; Back then lands on the entry
/// underneath, the trap swallows that navigation (the router never hears of it)
/// and calls `onBack`. Leaving the mode another way ([release]) removes the extra
/// entry again, so the next Back leaves the page as usual.
///
/// On platforms without browser history (the native apps use the player's
/// PopScope) every call is a no-op.
class BackTrap {
  BackTrap([BrowserHistory? history]) : _history = history ?? BrowserHistory.platform();

  final BrowserHistory? _history;
  VoidCallback? _onBack;
  VoidCallback? _rearm;
  bool _listening = false;
  bool _releasing = false;

  /// Whether Back currently leaves the mode.
  bool get armed => _onBack != null;

  void arm(VoidCallback onBack) {
    final h = _history;
    if (h == null) return;
    if (_releasing) {
      // Our own Back from [release] hasn't landed yet: arm again once it has.
      _rearm = onBack;
      return;
    }
    if (_onBack != null) {
      _onBack = onBack;
      return;
    }
    _onBack = onBack;
    h.pushDuplicate();
    if (!_listening) {
      _listening = true;
      h.listen(_onPop);
    }
  }

  /// The mode was left by other means (Exit button): drop the extra entry.
  void release() {
    final h = _history;
    _rearm = null;
    if (h == null || _onBack == null || _releasing) return;
    _onBack = null;
    _releasing = true;
    h.back();
  }

  /// The screen is going away: stop listening. The extra entry, if any, stays: going
  /// back in history now would undo the navigation that is closing the screen.
  void dispose() {
    _onBack = null;
    _rearm = null;
    if (_listening) _history?.unlisten();
    _listening = false;
  }

  /// A Back landed on our entry. Returns whether the trap handled it (the event is
  /// then hidden from the router).
  bool _onPop() {
    if (_releasing) {
      _releasing = false;
      final again = _rearm;
      _rearm = null;
      if (again != null) arm(again);
      return true;
    }
    final cb = _onBack;
    if (cb == null) return false;
    _onBack = null;
    cb();
    return true;
  }
}
