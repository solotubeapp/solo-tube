import 'package:material_ui/material_ui.dart';

import '../theme/colors.dart';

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
    builder: builder,
  );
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
  static Color colorOf(BuildContext context) => Theme.of(context).brightness == Brightness.dark ? StColors.sheet : context.pal.surface;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final mq = MediaQuery.of(context);
    return Container(
      constraints: BoxConstraints(maxHeight: mq.size.height * maxHeightFactor),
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
        decoration: BoxDecoration(color: const Color(0xFF5A5A5A), borderRadius: BorderRadius.circular(3)),
      ),
    ),
  );
}
