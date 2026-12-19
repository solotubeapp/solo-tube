import 'package:material_ui/material_ui.dart';

/// The smallest comfortable touch target: 44 pt on iOS (Human Interface
/// Guidelines), 48 dp on Android (Material). The web build follows the phone it
/// runs on as far as Flutter can tell (iPhone browsers report iOS).
double minTapTarget(BuildContext context) => switch (Theme.of(context).platform) {
  TargetPlatform.android || TargetPlatform.fuchsia => 48,
  _ => 44,
};

/// Gives a small control (a 36 px chip, a 30 px pill) a full-size touch target
/// without changing how it looks: the control stays its size, centered in an
/// invisible area of at least [minTapTarget] each way that answers taps too.
///
/// The screen-reader node covers the whole area, so VoiceOver / TalkBack frames
/// match what a finger can hit. Pass [label] (and [button], [toggled]) to describe
/// it; the control's own semantics are then left out.
class TapTarget extends StatelessWidget {
  const TapTarget({
    super.key,
    required this.child,
    required this.onTap,
    this.label,
    this.button = true,
    this.toggled,
    this.selected,
    this.width = true,
    this.height = true,
    this.alignment = Alignment.center,
  });

  final Widget child;
  final VoidCallback? onTap;
  final String? label;
  final bool button;
  final bool? toggled, selected;

  /// Whether to grow the width / the height (a row of chips with fixed gaps may
  /// only grow tall).
  final bool width, height;

  /// Where the control sits in the touch area (a chip on the bottom edge of a
  /// row keeps its place, its touch area reaching up).
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) {
    final min = minTapTarget(context);
    Widget area = GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTap: onTap,
      child: ConstrainedBox(
        constraints: BoxConstraints(minWidth: width ? min : 0, minHeight: height ? min : 0),
        child: Align(alignment: alignment, widthFactor: 1, heightFactor: 1, child: child),
      ),
    );
    if (label != null) {
      area = Semantics(
        container: true,
        button: button,
        enabled: onTap != null,
        toggled: toggled,
        selected: selected,
        label: label,
        onTap: onTap,
        excludeSemantics: true,
        child: area,
      );
    }
    return area;
  }
}
