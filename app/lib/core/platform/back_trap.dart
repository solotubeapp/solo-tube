import 'package:flutter/foundation.dart';

import 'browser_history.dart';

/// Makes the browser's Back button leave a mode (the player's web fullscreen, an
/// open bottom sheet or dialog) instead of the page (review #7, QA round 4 #3).
///
/// [arm] adds a history entry for the same address; Back then lands on the entry
/// underneath, the trap swallows that navigation (the router never hears of it)
/// and calls `onBack`. Leaving the mode another way ([release]) removes the extra
/// entry again, so the next Back leaves the page as usual.
///
/// Traps on the same history stack up: a sheet opened over the web fullscreen arms
/// a second trap, and Back closes the sheet first, then leaves fullscreen.
///
/// On platforms without browser history (the native apps use the Navigator and
/// PopScope) every call is a no-op.
class BackTrap {
  BackTrap([BrowserHistory? history]) : _history = history ?? BrowserHistory.platform();

  final BrowserHistory? _history;
  VoidCallback? _onBack;
  VoidCallback? _rearm;
  bool _listening = false;
  bool _releasing = false;
  bool _disposeWhenReleased = false;

  /// Whether Back currently leaves the mode.
  bool get armed => _onBack != null;

  bool _passThrough = false;

  /// Called from the `onBack` callback when the mode is already gone (closed in the
  /// app a moment ago, its entry not yet dropped): the Back that landed on the
  /// stale entry was meant for what is underneath, so the trap goes back once
  /// more for it and stops listening. Without this, "Leave" in a confirm sheet
  /// that then navigates back would be swallowed by the sheet's entry (QA round 6
  /// Android N2).
  void passThrough() => _passThrough = true;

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
    _listen(h);
    _BackHub.of(h).raise(this);
    h.pushDuplicate();
  }

  /// The mode was left by other means (Exit button, a tap outside the sheet): drop
  /// the extra entry.
  ///
  /// When [onlyIf] is given it is asked first; returning false keeps the entry (for
  /// example the app navigated to another page meanwhile, and going back now would
  /// undo that navigation).
  void release({bool Function()? onlyIf}) {
    final h = _history;
    _rearm = null;
    if (h == null || _onBack == null || _releasing) return;
    _onBack = null;
    if (onlyIf != null && !onlyIf()) return;
    _releasing = true;
    _BackHub.of(h).raise(this);
    h.back();
  }

  /// [release], then [dispose] once the browser has gone back (until then the
  /// trap keeps listening, so its own Back never reaches the router).
  void close({bool Function()? onlyIf}) {
    release(onlyIf: onlyIf);
    if (_releasing) {
      _disposeWhenReleased = true;
    } else {
      dispose();
    }
  }

  /// The screen is going away: stop listening. The extra entry, if any, stays: going
  /// back in history now would undo the navigation that is closing the screen.
  void dispose() {
    _onBack = null;
    _rearm = null;
    final h = _history;
    if (_listening && h != null) _BackHub.of(h).remove(this);
    _listening = false;
  }

  void _listen(BrowserHistory h) {
    if (_listening) return;
    _listening = true;
    _BackHub.of(h).add(this);
  }

  /// A Back landed on our entry. Returns whether the trap handled it (the event is
  /// then hidden from the router).
  bool _onPop() {
    if (_releasing) {
      _releasing = false;
      if (_disposeWhenReleased) {
        dispose();
        return true;
      }
      final again = _rearm;
      _rearm = null;
      if (again != null) arm(again);
      return true;
    }
    final cb = _onBack;
    if (cb == null) return false;
    _onBack = null;
    cb();
    if (_passThrough) {
      _passThrough = false;
      final h = _history;
      dispose();
      h?.back();
    }
    return true;
  }
}

/// The traps listening to one browser history. A Back goes to the trap whose own
/// Back ([BackTrap.release]) is on its way first, otherwise to the trap armed last.
class _BackHub {
  _BackHub(this._history);

  static final _hubs = Expando<_BackHub>();

  static _BackHub of(BrowserHistory h) => _hubs[h] ??= _BackHub(h);

  final BrowserHistory _history;
  final _traps = <BackTrap>[]; // oldest first

  void add(BackTrap t) {
    if (_traps.contains(t)) return;
    _traps.add(t);
    if (_traps.length == 1) _history.listen(_onPop);
  }

  void remove(BackTrap t) {
    _traps.remove(t);
    if (_traps.isEmpty) _history.unlisten();
  }

  /// [t] armed or is releasing: it is now the newest.
  void raise(BackTrap t) {
    if (_traps.remove(t)) _traps.add(t);
  }

  bool _onPop() {
    for (final t in _traps) {
      if (t._releasing) return t._onPop();
    }
    for (final t in _traps.reversed.toList()) {
      if (t.armed) return t._onPop();
    }
    return false;
  }
}
