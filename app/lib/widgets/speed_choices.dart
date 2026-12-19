import 'package:material_ui/material_ui.dart';

import 'sheets.dart' show SheetRoom;

/// The playback speeds offered by the player and Clips.
const playbackRates = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

/// "0.75", "1", "2": a speed as shown on a chip.
String formatRate(double r) => r == r.roundToDouble() ? r.toStringAsFixed(0) : r.toString();

/// Below this window height the speeds are a row of chips instead of a list: six
/// 56 px rows and a title don't fit a phone held sideways (QA round 6 iPhone L1:
/// "2x" was below the screen edge with no sign that the list scrolls).
const compactSpeedsBelow = 520.0;

/// The height the list of speeds needs in a sheet (six rows and the title). A
/// sheet kept under a tablet's subtitle line ([SheetRoom]) with less room shows
/// chips (QA round 7 iPad M1).
const speedListHeight = 6 * 56.0 + 72;

/// The speed choices of a "Playback speed" sheet: a list of rows, or on a short
/// window one or two rows of chips, all visible without scrolling. Either way they
/// are radio buttons to a screen reader, the current speed checked (QA round 7
/// iPhone L8).
class SpeedChoices extends StatelessWidget {
  const SpeedChoices({super.key, required this.current, required this.onPick, required this.textColor, required this.checkColor});

  final double current;
  final ValueChanged<double> onPick;
  final Color textColor;
  final Color checkColor;

  /// Chips on a short [window], or in a sheet with less [room] than the list needs.
  @visibleForTesting
  static bool compactFor(Size window, {double? room}) => window.height < compactSpeedsBelow || (room != null && room < speedListHeight);

  /// One choice, as a screen reader hears it: a radio button, checked or not.
  static Widget _radio(bool selected, Widget child) => MergeSemantics(
    child: Semantics(inMutuallyExclusiveGroup: true, checked: selected, child: child),
  );

  @override
  Widget build(BuildContext context) {
    if (compactFor(MediaQuery.sizeOf(context), room: SheetRoom.maybeOf(context))) {
      return Padding(
        key: const ValueKey('speed-chips'),
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final r in playbackRates)
              _radio(
                current == r,
                ChoiceChip(
                label: Text('${formatRate(r)}x', style: TextStyle(fontWeight: FontWeight.w600, color: textColor)),
                selected: current == r,
                showCheckmark: false,
                selectedColor: checkColor.withValues(alpha: 0.28),
                side: BorderSide(color: current == r ? checkColor : textColor.withValues(alpha: 0.3)),
                materialTapTargetSize: MaterialTapTargetSize.padded,
                onSelected: (_) => onPick(r),
                ),
              ),
          ],
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final r in playbackRates)
          _radio(
            current == r,
            ListTile(
              title: Text(
                r == 1.0 ? 'Normal (1x)' : '${formatRate(r)}x',
                style: TextStyle(color: textColor, fontWeight: FontWeight.w600),
              ),
              selected: current == r,
              trailing: current == r ? Icon(Icons.check_rounded, color: checkColor) : null,
              onTap: () => onPick(r),
            ),
          ),
      ],
    );
  }
}
