import 'package:material_ui/material_ui.dart';

/// Where the player's controls sit (so the hidden ones keep the same frames).
enum HiddenControlsLayout {
  portrait,
  compactFullscreen,
  fullscreen,

  /// Landscape on a short screen: play / pause in the bar at the bottom.
  fullscreenBar,
}

/// The player's main controls while they are faded out: invisible, untouchable
/// for fingers (a tap on the video still shows the controls), but still there for
/// VoiceOver and TalkBack, so a screen-reader user can always pause or leave
/// fullscreen (QA round 4 #6). Each node sits where its visible button does.
class HiddenPlayerControls extends StatelessWidget {
  const HiddenPlayerControls({
    super.key,
    required this.playing,
    required this.onPlayPause,
    required this.layout,
    required this.onFullscreen,
    required this.onExitFullscreen,
    this.exitLabel = 'Exit fullscreen',
  });

  final bool playing;
  final VoidCallback onPlayPause, onFullscreen, onExitFullscreen;
  final HiddenControlsLayout layout;

  /// The corner button of the fullscreen layouts: "Exit fullscreen", or "Back" on
  /// a phone held sideways (no fullscreen to exit there).
  final String exitLabel;

  @override
  Widget build(BuildContext context) {
    Widget node(String label, VoidCallback onTap, double size) => Semantics(
      key: ValueKey('hidden-control-$label'),
      container: true,
      button: true,
      label: label,
      onTap: onTap,
      child: SizedBox(width: size, height: size),
    );
    final compact = layout == HiddenControlsLayout.compactFullscreen;
    // Empty boxes take no pointer events: a tap goes to the video's gesture layer.
    return Stack(
      fit: StackFit.expand,
      children: [
        // Screen readers read top to bottom: the corner button first, as when shown.
        if (layout == HiddenControlsLayout.portrait)
          Positioned(right: 8, top: 8, child: node('Fullscreen', onFullscreen, 44))
        else
          Positioned(left: compact ? 8 : 44, top: compact ? 8 : 14, child: node(exitLabel, onExitFullscreen, 44)),
        if (layout == HiddenControlsLayout.fullscreenBar)
          // After the previous-sentence button (44) and its gap (12) in the bar.
          Positioned(left: 44 + 12 + 44 + 12, bottom: 12, child: node(playing ? 'Pause' : 'Play', onPlayPause, 48))
        else
          Center(child: node(playing ? 'Pause' : 'Play', onPlayPause, layout == HiddenControlsLayout.fullscreen ? 64 : 56)),
      ],
    );
  }
}
