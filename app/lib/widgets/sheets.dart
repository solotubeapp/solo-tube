import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/colors.dart';

/// How tall a sheet may grow so that what it was opened for stays in view above it:
/// on a tablet, the player's subtitle line with the tapped word (QA round 5 iPad
/// H3). Sheets opened from inside such a sheet (AI explain, a limit) keep the same
/// room ([showAppSheet] passes it on).
///
/// While the keyboard is open the room doesn't apply: the sheet's text field needs
/// the height.
class SheetRoom extends InheritedWidget {
  const SheetRoom({super.key, required this.maxHeight, this.source, required super.child});

  /// The most the sheet may take; null: no limit.
  final double? maxHeight;

  /// Where [maxHeight] comes from when it follows the screen ([LiveSheetRoom]): a
  /// rotation moves the subtitle line, and sheets opened from this one follow too.
  final ValueListenable<double?>? source;

  /// A sheet shorter than this isn't usable: below it the room is not kept.
  static const minHeight = 280.0;

  static SheetRoom? _of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<SheetRoom>();

  static double? maybeOf(BuildContext context) => _of(context)?.maxHeight;

  /// [height], or less if the room above says so.
  static double limit(BuildContext context, double height) {
    final room = maybeOf(context);
    if (room == null || MediaQuery.viewInsetsOf(context).bottom > 0) return height;
    return math.min(height, math.max(room, minHeight));
  }

  @override
  bool updateShouldNotify(SheetRoom old) => old.maxHeight != maxHeight;
}

/// A [SheetRoom] that follows [room] as it changes (null: no limit). The sheet keeps
/// its state when the room changes, so a rotation re-sizes an open sheet.
class LiveSheetRoom extends StatelessWidget {
  const LiveSheetRoom({super.key, required this.room, required this.child});

  final ValueListenable<double?> room;
  final Widget child;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<double?>(
    valueListenable: room,
    builder: (context, r, child) => SheetRoom(maxHeight: r, source: room, child: child!),
    child: child,
  );
}

/// Opens a modal bottom sheet the way every sheet in the app should open:
///
/// * on the root navigator, so a sheet opened from a tab (Clips, Words, Profile)
///   covers the bottom navigation bar instead of sliding in underneath it;
/// * scroll-controlled, so a tall sheet can use the height it needs (each sheet
///   caps its own height and scrolls inside);
/// * with a transparent route background: the sheet paints its own surface, for
///   example with [SheetSurface] (the app theme's sheet background is transparent).
///
/// Sheets must keep their content clear of the home indicator themselves
/// ([SheetSurface] does).
///
/// A [SheetRoom] above [context] (a sheet opened from the player's word sheet) is
/// kept for the new sheet.
Future<T?> showAppSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Color? barrierColor,
  bool isDismissible = true,
  bool enableDrag = true,
}) {
  return showModalBottomSheet<T>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    elevation: 0,
    barrierColor: barrierColor,
    isDismissible: isDismissible,
    enableDrag: enableDrag,
    builder: keepSheetRoom(context, builder),
  );
}

/// [builder], inside the [SheetRoom] that [context] has, if any: a sheet opened from
/// a sheet keeps the room the first one had.
WidgetBuilder keepSheetRoom(BuildContext context, WidgetBuilder builder) {
  final scope = SheetRoom._of(context);
  final source = scope?.source;
  if (source != null) return (c) => LiveSheetRoom(room: source, child: builder(c));
  final room = scope?.maxHeight;
  if (room == null) return builder;
  return (c) => SheetRoom(maxHeight: room, child: builder(c));
}

/// The background of a bottom sheet: the sheet color with rounded top corners and
/// a hairline top border, a grab handle, and padding that keeps [child] above the
/// home indicator. Content taller than [maxHeightFactor] of the screen scrolls.
class SheetSurface extends StatelessWidget {
  const SheetSurface({super.key, required this.child, this.padding = const EdgeInsets.fromLTRB(20, 0, 20, 20), this.maxHeightFactor = 0.9, this.handle = true});

  final Widget child;

  /// Padding around [child]; the bottom safe-area inset is added to its bottom.
  final EdgeInsets padding;
  final double maxHeightFactor;
  final bool handle;

  /// The sheet color for the current theme.
  static Color colorOf(BuildContext context) => context.pal.sheet;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final mq = MediaQuery.of(context);
    return Container(
      constraints: BoxConstraints(maxHeight: SheetRoom.limit(context, mq.size.height * maxHeightFactor)),
      decoration: BoxDecoration(
        color: colorOf(context),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(top: BorderSide(color: p.border)),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (handle) const SheetHandle() else const SizedBox(height: 12),
            Flexible(
              child: SingleChildScrollView(
                padding: padding.copyWith(bottom: padding.bottom + mq.padding.bottom),
                child: child,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The grab handle at the top of a sheet.
class SheetHandle extends StatelessWidget {
  const SheetHandle({super.key});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 10, bottom: 14),
    child: Center(
      child: Container(
        width: 40,
        height: 5,
        decoration: BoxDecoration(color: context.pal.handle, borderRadius: BorderRadius.circular(3)),
      ),
    ),
  );
}

/// Asks the learner to confirm an action, in the app's sheet style (not the stock
/// Material dialog). When [action] is given the sheet stays open while it runs:
/// the confirm button shows progress, and if the action throws, the sheet shows
/// [errorText] for the error and offers to try again. Returns true only once the
/// action has succeeded (or, without an action, when the learner confirmed).
Future<bool> showConfirmSheet({
  required BuildContext context,
  required String title,
  required String body,
  required String confirmLabel,
  bool destructive = false,
  Future<void> Function()? action,
  String Function(Object error)? errorText,
  Key? confirmKey,
}) async {
  final ok = await showAppSheet<bool>(
    context: context,
    builder: (_) => ConfirmSheet(
      title: title,
      body: body,
      confirmLabel: confirmLabel,
      destructive: destructive,
      action: action,
      errorText: errorText,
      confirmKey: confirmKey,
    ),
  );
  return ok == true;
}

/// The body of [showConfirmSheet].
class ConfirmSheet extends StatefulWidget {
  const ConfirmSheet({
    super.key,
    required this.title,
    required this.body,
    required this.confirmLabel,
    this.destructive = false,
    this.action,
    this.errorText,
    this.confirmKey,
    this.cancelLabel = 'Cancel',
  });

  final String title, body, confirmLabel;

  /// The second button, which pops false.
  final String cancelLabel;
  final bool destructive;
  final Future<void> Function()? action;
  final String Function(Object error)? errorText;
  final Key? confirmKey;

  @override
  State<ConfirmSheet> createState() => _ConfirmSheetState();
}

class _ConfirmSheetState extends State<ConfirmSheet> {
  bool _busy = false;
  String? _error;

  Future<void> _confirm() async {
    final action = widget.action;
    if (action == null) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = widget.errorText?.call(e) ?? 'Something went wrong. Check your connection and try again.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final fill = widget.destructive ? p.danger : p.primaryFill;
    final ink = widget.destructive ? p.bg : p.primaryInk;
    return PopScope(
      canPop: !_busy, // the action is running: the result must not be lost
      child: SheetSurface(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              header: true,
              child: Text(widget.title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800, height: 1.25)),
            ),
            const SizedBox(height: 10),
            Text(widget.body, style: TextStyle(fontSize: 14, height: 1.5, color: p.text2)),
            if (_error != null) ...[
              const SizedBox(height: 14),
              Semantics(
                liveRegion: true,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.error_outline_rounded, size: 18, color: p.danger),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(_error!, style: TextStyle(fontSize: 14, height: 1.4, color: p.danger, fontWeight: FontWeight.w600)),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 20),
            SizedBox(
              height: 52,
              child: FilledButton(
                key: widget.confirmKey,
                onPressed: _busy ? null : _confirm,
                style: FilledButton.styleFrom(
                  backgroundColor: fill,
                  foregroundColor: ink,
                  disabledBackgroundColor: fill.withValues(alpha: 0.7),
                  disabledForegroundColor: ink,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, fontFamily: 'Inter'),
                ),
                child: _busy
                    ? SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.2, color: ink))
                    : Text(_error != null ? 'Try again' : widget.confirmLabel),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: 48,
              child: TextButton(
                onPressed: _busy ? null : () => Navigator.of(context).pop(false),
                style: TextButton.styleFrom(foregroundColor: p.text2),
                child: Text(widget.cancelLabel, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
