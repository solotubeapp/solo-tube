import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/seasonal.dart';
import '../../theme/seasonal_art.dart';

/// A pack's light effect over the top of Home: snow, falling blossoms, rising
/// lanterns, fireworks or bats.
///
/// Cheap by design: one [Ticker], a dozen particles whose positions are pure functions
/// of time (nothing allocated per frame), one [CustomPainter] repainting through a
/// listenable (no widget rebuilds) behind a [RepaintBoundary]. It plays for [runFor]
/// then fades out and stops its ticker; it plays again when Home is shown again or the
/// app returns to the foreground. Tickers stop by themselves while Home is covered
/// (another route, another tab: [TickerMode]) or the app is in the background. The
/// caller leaves it out when the learner or the device turned animations off.
class SeasonalEffectLayer extends StatefulWidget {
  const SeasonalEffectLayer({
    super.key,
    required this.effect,
    required this.brightness,
    this.runFor = const Duration(seconds: 24),
    this.keepClear = const [],
  });
  final SeasonalEffect effect;
  final Brightness brightness;
  final Duration runFor;

  /// Widgets the particles stay off (review #24: the logo, the tab chips): a
  /// particle fades out as it nears one.
  final List<GlobalKey> keepClear;

  /// Fade-out at the end of a run.
  static const fade = Duration(seconds: 2);

  @override
  State<SeasonalEffectLayer> createState() => _SeasonalEffectLayerState();
}

class _SeasonalEffectLayerState extends State<SeasonalEffectLayer> with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final Ticker _ticker = createTicker(_onTick);
  final _time = ValueNotifier<double>(0); // seconds since the run started
  bool _tickerWasEnabled = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _start();
  }

  void _start() {
    _time.value = 0;
    if (_ticker.isActive) _ticker.stop();
    _ticker.start();
  }

  void _onTick(Duration elapsed) {
    final total = widget.runFor + SeasonalEffectLayer.fade;
    if (elapsed >= total) {
      _ticker.stop();
      _time.value = total.inMicroseconds / 1e6;
      return;
    }
    _time.value = elapsed.inMicroseconds / 1e6;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Home shown again (route popped, tab selected): play another run.
    final enabled = TickerMode.valuesOf(context).enabled;
    if (enabled && !_tickerWasEnabled) _start();
    _tickerWasEnabled = enabled;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_ticker.isActive) _start();
  }

  @override
  void didUpdateWidget(SeasonalEffectLayer old) {
    super.didUpdateWidget(old);
    if (old.effect != widget.effect) _start();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    _time.dispose();
    super.dispose();
  }

  /// Whether a run is playing (tests).
  @visibleForTesting
  bool get running => _ticker.isActive;

  final _self = GlobalKey();

  /// Where the [SeasonalEffectLayer.keepClear] widgets are, in this layer's space.
  List<Rect> _clearRects() {
    final me = _self.currentContext?.findRenderObject();
    if (me is! RenderBox || !me.attached) return const [];
    return [
      for (final k in widget.keepClear)
        if (k.currentContext?.findRenderObject() case final RenderBox box when box.attached && box.hasSize)
          box.localToGlobal(Offset.zero, ancestor: me) & box.size,
    ];
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: RepaintBoundary(
      child: CustomPaint(
        key: _self,
        painter: SeasonalEffectPainter(
          effect: widget.effect,
          dark: widget.brightness == Brightness.dark,
          time: _time,
          runFor: widget.runFor.inMicroseconds / 1e6,
          keepClear: widget.keepClear.isEmpty ? null : _clearRects,
        ),
        size: Size.infinite,
      ),
    ),
  );
}

/// Paints one frame of an effect at [time] seconds.
class SeasonalEffectPainter extends CustomPainter {
  SeasonalEffectPainter({required this.effect, required this.dark, required this.time, required this.runFor, this.keepClear}) : super(repaint: time);
  final SeasonalEffect effect;
  final bool dark;
  final ValueListenable<double> time;
  final double runFor;

  /// Areas to keep clear (read each frame: they can move as the page lays out).
  final List<Rect> Function()? keepClear;
  List<Rect> _clear = const [];

  /// How visible a particle at [p] (of [radius]) may be: 0 on or right next to a
  /// kept-clear area, rising to 1 over [fadeDistance] away from it.
  @visibleForTesting
  double clearance(Offset p, [double radius = 0]) {
    var v = 1.0;
    for (final r in _clear) {
      final dx = math.max(0.0, math.max(r.left - p.dx, p.dx - r.right));
      final dy = math.max(0.0, math.max(r.top - p.dy, p.dy - r.bottom));
      final d = math.sqrt(dx * dx + dy * dy) - margin - radius;
      v = math.min(v, (d / fadeDistance).clamp(0.0, 1.0));
    }
    return v;
  }

  static const margin = 6.0, fadeDistance = 18.0;

  static const particles = 14;

  /// A stable pseudo-random number in [0, 1) for particle [i], channel [k].
  static double rnd(int i, int k) {
    final x = math.sin(i * 12.9898 + k * 78.233) * 43758.5453;
    return x - x.floorToDouble();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final t = time.value;
    // Fade in over the first second, out over the last two.
    final fadeIn = (t / 1.0).clamp(0.0, 1.0);
    final fadeOut = (1 - (t - runFor) / (SeasonalEffectLayer.fade.inMilliseconds / 1000)).clamp(0.0, 1.0);
    final master = fadeIn * fadeOut;
    if (master <= 0 || size.isEmpty) return;
    _clear = keepClear?.call() ?? const [];
    switch (effect) {
      case SeasonalEffect.snow:
        _snow(canvas, size, t, master);
      case SeasonalEffect.blossoms:
        _blossoms(canvas, size, t, master);
      case SeasonalEffect.lanterns:
        _lanterns(canvas, size, t, master);
      case SeasonalEffect.fireworks:
        _fireworks(canvas, size, t, master);
      case SeasonalEffect.bats:
        _bats(canvas, size, t, master);
      case SeasonalEffect.none:
        break;
    }
  }

  /// Particles fade out over the lower third of the layer, so they never cut off hard
  /// over the feed.
  double _edge(double y, Size size) => (1 - ((y / size.height) - 0.62) / 0.38).clamp(0.0, 1.0);

  final _paint = Paint();

  void _snow(Canvas c, Size s, double t, double a) {
    final color = dark ? const Color(0xFFFFFFFF) : const Color(0xFF9FB3C8);
    for (var i = 0; i < particles; i++) {
      final speed = 16 + 22 * rnd(i, 1);
      final r = 1.4 + 1.8 * rnd(i, 2);
      final span = s.height + 20;
      final y = (rnd(i, 3) * span + t * speed) % span - 10;
      final x = rnd(i, 4) * s.width + math.sin(t * (0.6 + rnd(i, 5)) + i) * 10;
      _paint.color = color.withValues(alpha: a * _edge(y, s) * clearance(Offset(x, y)) * (dark ? 0.75 : 0.9));
      c.drawCircle(Offset(x, y), r, _paint);
    }
  }

  void _blossoms(Canvas c, Size s, double t, double a) {
    final colors = dark ? const [Color(0xFFF9A8C0), Color(0xFFF2D06B)] : const [Color(0xFFF07FA6), Color(0xFFE0A800)];
    for (var i = 0; i < particles - 4; i++) {
      final speed = 14 + 16 * rnd(i, 1);
      final span = s.height + 24;
      final y = (rnd(i, 3) * span + t * speed) % span - 12;
      final x = rnd(i, 4) * s.width + math.sin(t * (0.5 + rnd(i, 5)) + i * 2) * 16;
      final rot = t * (0.8 + rnd(i, 6)) + i;
      _paint.color = colors[i % 5 == 0 ? 1 : 0].withValues(alpha: a * _edge(y, s) * clearance(Offset(x, y)) * 0.9);
      c.save();
      c.translate(x, y);
      c.rotate(rot);
      c.drawOval(Rect.fromCenter(center: Offset.zero, width: 7 + 3 * rnd(i, 7), height: 4.5), _paint);
      c.restore();
    }
  }

  void _lanterns(Canvas c, Size s, double t, double a) {
    for (var i = 0; i < 6; i++) {
      final speed = 9 + 8 * rnd(i, 1);
      final span = s.height + 40;
      final y = s.height + 20 - ((rnd(i, 3) * span + t * speed) % span);
      final x = rnd(i, 4) * s.width + math.sin(t * 0.7 + i) * 8;
      final r = 4 + 2.5 * rnd(i, 2);
      final alpha = a * _edge(y, s) * clearance(Offset(x, y), r * 2.2) * (dark ? 0.85 : 0.75);
      _paint.color = const Color(0xFFFFB86B).withValues(alpha: alpha * 0.25);
      c.drawCircle(Offset(x, y), r * 2.2, _paint);
      _paint.color = const Color(0xFFE5533A).withValues(alpha: alpha);
      c.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(x, y), width: r * 1.7, height: r * 2.2), Radius.circular(r * 0.7)), _paint);
      _paint.color = const Color(0xFFFFE7A3).withValues(alpha: alpha);
      c.drawCircle(Offset(x, y), r * 0.35, _paint);
    }
  }

  void _fireworks(Canvas c, Size s, double t, double a) {
    // A burst every 1.6 s at a stable random spot in the upper part, each living 1.4 s.
    const every = 1.6, life = 1.4;
    final colors = dark
        ? const [Color(0xFFF2D06B), Color(0xFF5CEB93), Color(0xFFB9A8F0), Color(0xFFF2A7A0)]
        : const [Color(0xFFC9A45C), Color(0xFF11873A), Color(0xFF6A56C9), Color(0xFFB3261E)];
    final n = (t / every).floor();
    for (var k = math.max(0, n - 1); k <= n; k++) {
      final age = t - k * every;
      if (age < 0 || age > life) continue;
      final p = age / life;
      final at = Offset((0.12 + 0.76 * rnd(k, 1)) * s.width, (0.15 + 0.35 * rnd(k, 2)) * s.height);
      final ease = 1 - math.pow(1 - p, 3).toDouble();
      SeasonalArtPainter.burst(c, at, 10 + 16 * rnd(k, 3) * ease + 8 * ease, colors[k % colors.length], 10, alpha: a * (1 - p) * clearance(at, 34) * 0.9);
    }
  }

  void _bats(Canvas c, Size s, double t, double a) {
    final color = dark ? const Color(0xFF9A7CC0) : const Color(0xFF3A1F4D);
    for (var i = 0; i < 4; i++) {
      final speed = 26 + 18 * rnd(i, 1);
      final span = s.width + 60;
      final x = (rnd(i, 3) * span + t * speed) % span - 30;
      final y = (0.15 + 0.45 * rnd(i, 4)) * s.height + math.sin(t * 2 + i) * 6;
      final flap = 0.35 + 0.65 * (0.5 + 0.5 * math.sin(t * 12 + i * 1.7));
      SeasonalArtPainter.bat(c, Offset(x, y), 0.55 + 0.25 * rnd(i, 2), color.withValues(alpha: a * _edge(y, s) * clearance(Offset(x, y), 14) * 0.85), flap: flap);
    }
  }

  @override
  bool shouldRepaint(SeasonalEffectPainter old) => old.effect != effect || old.dark != dark || old.time != time || old.runFor != runFor;
}
