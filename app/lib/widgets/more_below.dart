import 'package:material_ui/material_ui.dart';

/// A scroll view's content that runs on below the fold fades out at the bottom,
/// so the learner can tell there is more to read (QA round 4 #8: text cut by the
/// buttons under it looked like the end of the page). [child] is the scroll view;
/// the fade goes once its end is reached.
class MoreBelowFade extends StatefulWidget {
  const MoreBelowFade({super.key, required this.child, required this.color, this.height = 36});

  final Widget child;

  /// The page's background, which the content fades into.
  final Color color;
  final double height;

  @override
  State<MoreBelowFade> createState() => _MoreBelowFadeState();
}

class _MoreBelowFadeState extends State<MoreBelowFade> {
  bool _more = false;

  bool _onMetrics(ScrollMetrics m) {
    final more = m.extentAfter > 1;
    if (more != _more) setState(() => _more = more);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (n) => _onMetrics(n.metrics),
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) => n.depth == 0 && _onMetrics(n.metrics),
        child: Stack(
          children: [
            widget.child,
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: widget.height,
              child: IgnorePointer(
                child: AnimatedOpacity(
                  key: const ValueKey('more-below-fade'),
                  opacity: _more ? 1 : 0,
                  duration: const Duration(milliseconds: 150),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [widget.color.withValues(alpha: 0), widget.color],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
