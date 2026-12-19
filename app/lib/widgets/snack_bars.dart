import 'package:material_ui/material_ui.dart';

/// How long a snack bar with an action (Undo, View, Settings) stays up.
const actionSnackBarDuration = Duration(seconds: 4);

/// With a screen reader on, the learner needs longer to reach the action.
const accessibleActionSnackBarDuration = Duration(seconds: 10);

/// A snack bar with an action that still goes away by itself (QA round 5 M3).
///
/// Flutter keeps a snack bar that has an action up until it is dismissed
/// ([SnackBar.persist] defaults to true then): "Saved for later · View" stayed for
/// minutes, over other screens, and a stray tap on Undo long after brought back a
/// word the learner had deleted.
SnackBar actionSnackBar(BuildContext context, {required Widget content, required SnackBarAction action}) => SnackBar(
  content: content,
  action: action,
  persist: false,
  duration: MediaQuery.accessibleNavigationOf(context) ? accessibleActionSnackBarDuration : actionSnackBarDuration,
);

/// Snack bars about the page they were shown on ("Removed “x” · Undo", "Saved for
/// later · View"): they close when the app moves to another page, so the message and
/// its action never follow the learner to a screen they aren't about (QA round 5 M3).
///
/// Plain messages that report something just done ("Premium is on for this device",
/// shown as the screen closes) are shown as usual and may outlive their page.
class PageSnackBars {
  PageSnackBars._();

  /// The app's one instance ([SnackBarsPerPage] clears it on a page change).
  static final instance = PageSnackBars._();

  final _open = <(ScaffoldMessengerState, ScaffoldFeatureController<SnackBar, SnackBarClosedReason>)>[];

  /// Whether a page-bound snack bar is up or waiting to show.
  bool get isShowing => _open.isNotEmpty;

  /// Shows [bar] in place of the current snack bar, until it times out, is
  /// dismissed or the page changes.
  void show(ScaffoldMessengerState messenger, SnackBar bar) {
    messenger.hideCurrentSnackBar();
    final c = messenger.showSnackBar(bar);
    final entry = (messenger, c);
    _open.add(entry);
    c.closed.whenComplete(() => _open.remove(entry));
  }

  /// Closes every page-bound snack bar (and the queue behind it).
  void clear() {
    final open = [..._open];
    _open.clear();
    for (final m in {for (final (m, _) in open) m}) {
      if (m.mounted) m.clearSnackBars();
    }
  }
}

/// Clears [PageSnackBars] when the app moves to another page (its path changes).
/// A change of the query alone (typing a search, swiping to the next clip) is the
/// same page.
class SnackBarsPerPage {
  SnackBarsPerPage({required this.changes, required String Function() path, PageSnackBars? snackBars})
    : _path = path,
      _snackBars = snackBars ?? PageSnackBars.instance,
      _last = path() {
    changes.addListener(_changed);
  }

  /// Notifies when the page may have changed (the router's delegate).
  final Listenable changes;
  final String Function() _path;
  final PageSnackBars _snackBars;
  String _last;

  void _changed() {
    final now = _path();
    if (now == _last) return;
    _last = now;
    _snackBars.clear();
  }

  void dispose() => changes.removeListener(_changed);
}
