import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'sheets.dart' show LiveSheetRoom;

/// Which edge a side panel slides in from.
enum PanelSide { left, right }

/// Tells the content of [showSheetOrPanel] which form it has now, so it can be a
/// full-height panel (no drag handle, square corners) or a bottom sheet.
class SheetForm extends InheritedWidget {
  const SheetForm({super.key, required this.panel, this.side = PanelSide.right, required super.child});

  /// A side panel; false: a bottom sheet.
  final bool panel;

  /// The edge the panel is on.
  final PanelSide side;

  static SheetForm? maybeOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<SheetForm>();

  /// Whether [context] is in a side panel.
  static bool isPanel(BuildContext context) => maybeOf(context)?.panel ?? false;

  @override
  bool updateShouldNotify(SheetForm old) => old.panel != panel || old.side != side;
}

/// The width of a side panel in a [windowWidth] wide window: wide enough for a long
/// word on one line, never more than half the window.
double sidePanelWidth(double windowWidth) => (windowWidth * 0.5).clamp(320.0, 440.0).clamp(0.0, windowWidth);

/// Opens [builder] as a side panel or as a bottom sheet, and picks the form again
/// on every build: [panel] is asked with the current window whenever it changes (a
/// rotation) and whenever [refresh] notifies. The content keeps its state when the
/// form changes, so a word sheet opened in portrait becomes the landscape panel
/// when the device is turned, and back (QA round 6 iPhone M1, iPad M1).
///
/// The bottom sheet is at most 640 wide, follows [room] when given ([LiveSheetRoom]:
/// the height under the subtitle line, measured again after a rotation) and can be
/// dragged down to close. The panel takes the full height on the [side] edge, with
/// [panelTheme] (the dark player's panel stays dark in Light mode).
Future<T?> showSheetOrPanel<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  required bool Function(BuildContext context) panel,
  Listenable? refresh,
  PanelSide side = PanelSide.right,
  double Function(double windowWidth) panelWidth = sidePanelWidth,
  ThemeData? panelTheme,
  ValueListenable<double?>? room,
  Color? barrierColor,
}) {
  bool isPanel(BuildContext c) => panel(c);
  return showGeneralDialog<T>(
    context: context,
    useRootNavigator: true,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: barrierColor ?? Colors.black.withValues(alpha: 0.45),
    transitionDuration: const Duration(milliseconds: 220),
    pageBuilder: (c, _, _) => SheetOrPanel(
      builder: builder,
      panel: isPanel,
      refresh: refresh,
      side: side,
      panelWidth: panelWidth,
      panelTheme: panelTheme,
      room: room,
    ),
    transitionBuilder: (c, a, _, child) {
      final curved = CurvedAnimation(parent: a, curve: Curves.easeOutCubic);
      final from = !isPanel(c)
          ? const Offset(0, 1)
          : side == PanelSide.right
          ? const Offset(1, 0)
          : const Offset(-1, 0);
      return SlideTransition(position: Tween(begin: from, end: Offset.zero).animate(curved), child: child);
    },
  );
}

/// The page of [showSheetOrPanel]: the content as a panel or a bottom sheet.
@visibleForTesting
class SheetOrPanel extends StatefulWidget {
  const SheetOrPanel({
    super.key,
    required this.builder,
    required this.panel,
    this.refresh,
    this.side = PanelSide.right,
    this.panelWidth = sidePanelWidth,
    this.panelTheme,
    this.room,
  });

  final WidgetBuilder builder;
  final bool Function(BuildContext context) panel;
  final Listenable? refresh;
  final PanelSide side;
  final double Function(double windowWidth) panelWidth;
  final ThemeData? panelTheme;
  final ValueListenable<double?>? room;

  /// The bottom sheet's widest.
  static const maxSheetWidth = 640.0;

  @override
  State<SheetOrPanel> createState() => _SheetOrPanelState();
}

class _SheetOrPanelState extends State<SheetOrPanel> {
  static final _noRoom = ValueNotifier<double?>(null);

  // The content moves between the two forms without losing its state.
  final _content = GlobalKey(debugLabel: 'sheet-or-panel');

  @override
  Widget build(BuildContext context) {
    final refresh = widget.refresh;
    return refresh == null ? _build(context) : ListenableBuilder(listenable: refresh, builder: (context, _) => _build(context));
  }

  Widget _build(BuildContext context) {
    final asPanel = widget.panel(context);
    final room = widget.room;
    final body = widget.builder(context);
    final content = KeyedSubtree(
      key: _content,
      // The panel has the whole height: no room applies. One widget type either way,
      // so the content's state survives the switch.
      child: SheetForm(
        panel: asPanel,
        side: widget.side,
        child: LiveSheetRoom(room: room == null || asPanel ? _noRoom : room, child: body),
      ),
    );
    if (asPanel) {
      final size = MediaQuery.sizeOf(context);
      return Align(
        alignment: widget.side == PanelSide.right ? Alignment.centerRight : Alignment.centerLeft,
        child: SizedBox(
          key: const ValueKey('side-panel'),
          width: widget.panelWidth(size.width),
          height: double.infinity,
          child: Theme(
            data: widget.panelTheme ?? Theme.of(context),
            child: Material(
              color: Colors.transparent,
              child: SingleChildScrollView(child: content),
            ),
          ),
        ),
      );
    }
    return Align(
      alignment: Alignment.bottomCenter,
      child: ConstrainedBox(
        key: const ValueKey('bottom-sheet'),
        constraints: const BoxConstraints(maxWidth: SheetOrPanel.maxSheetWidth),
        child: _DragToClose(
          child: Material(color: Colors.transparent, child: content),
        ),
      ),
    );
  }
}

/// A bottom sheet that follows a downward drag and closes when let go far enough
/// down or fast enough, like a modal bottom sheet.
class _DragToClose extends StatefulWidget {
  const _DragToClose({required this.child});
  final Widget child;

  @override
  State<_DragToClose> createState() => _DragToCloseState();
}

class _DragToCloseState extends State<_DragToClose> {
  double _dy = 0;

  void _end(DragEndDetails d) {
    final height = context.size?.height ?? 0;
    final close = d.velocity.pixelsPerSecond.dy > 700 || (height > 0 && _dy > height * 0.35);
    if (close) {
      Navigator.of(context).maybePop();
    } else {
      setState(() => _dy = 0);
    }
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    onVerticalDragUpdate: (d) => setState(() => _dy = (_dy + d.delta.dy).clamp(0.0, double.infinity)),
    onVerticalDragEnd: _end,
    onVerticalDragCancel: () => setState(() => _dy = 0),
    child: Transform.translate(offset: Offset(0, _dy), child: widget.child),
  );
}
