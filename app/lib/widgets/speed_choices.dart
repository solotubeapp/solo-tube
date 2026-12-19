import 'package:material_ui/material_ui.dart';

/// The playback speeds offered by the player and Clips.
const playbackRates = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

/// "0.75", "1", "2": a speed as shown on a chip.
String formatRate(double r) => r == r.roundToDouble() ? r.toStringAsFixed(0) : r.toString();

/// Below this window height the speeds are a row of chips instead of a list: six
/// 56 px rows and a title don't fit a phone held sideways (QA round 6 iPhone L1:
/// "2x" was below the screen edge with no sign that the list scrolls).
const compactSpeedsBelow = 520.0;

/// The speed choices of a "Playback speed" sheet: a list of rows, or on a short
/// window one or two rows of chips, all visible without scrolling.
class SpeedChoices extends StatelessWidget {
  const SpeedChoices({super.key, required this.current, required this.onPick, required this.textColor, required this.checkColor});

  final double current;
  final ValueChanged<double> onPick;
  final Color textColor;
  final Color checkColor;

  @visibleForTesting
  static bool compactFor(Size window) => window.height < compactSpeedsBelow;

  @override
  Widget build(BuildContext context) {
    if (compactFor(MediaQuery.sizeOf(context))) {
      return Padding(
        key: const ValueKey('speed-chips'),
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final r in playbackRates)
              ChoiceChip(
                label: Text('${formatRate(r)}x', style: TextStyle(fontWeight: FontWeight.w600, color: textColor)),
                selected: current == r,
                showCheckmark: false,
                selectedColor: checkColor.withValues(alpha: 0.28),
                side: BorderSide(color: current == r ? checkColor : textColor.withValues(alpha: 0.3)),
                materialTapTargetSize: MaterialTapTargetSize.padded,
                onSelected: (_) => onPick(r),
              ),
          ],
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final r in playbackRates)
          ListTile(
            title: Text(
              r == 1.0 ? 'Normal (1x)' : '${formatRate(r)}x',
              style: TextStyle(color: textColor, fontWeight: FontWeight.w600),
            ),
            selected: current == r,
            trailing: current == r ? Icon(Icons.check_rounded, color: checkColor) : null,
            onTap: () => onPick(r),
          ),
      ],
    );
  }
}
