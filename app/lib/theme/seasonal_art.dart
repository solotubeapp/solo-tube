import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Header art of the seasonal packs (design HomeTet: a corner decoration behind the
/// Home header). Vector only, drawn into the top-right corner of its box in design
/// units (the canvas is 390 wide in the design; x is measured from the right edge).
///
/// The main shapes (moon, bursts, baubles) sit left of x ≈ 320 so a header button in
/// the corner (Home's Notifications bell, design x ≈ 350) never has art behind it;
/// [clear] also knocks a soft hole into the art around that button so smaller bits
/// (a twig, a string) can never touch it, whatever the pack or theme.
class SeasonalArtPainter extends CustomPainter {
  const SeasonalArtPainter({required this.packId, required this.brightness, this.clear});
  final String packId;
  final Brightness brightness;

  /// Centre (in this painter's box) of a control the art must keep clear of.
  final Offset? clear;

  /// Inside this radius around [clear] nothing is drawn; the art fades back in up
  /// to [clearFeather] (an icon button's 48 px hit box fits inside the solid part).
  static const clearRadius = 26.0, clearFeather = 34.0;

  bool get _dark => brightness == Brightness.dark;

  /// The art's footprint (right-aligned) in logical pixels.
  static const size = Size(190, 112);

  @override
  void paint(Canvas canvas, Size box) {
    final clear = this.clear;
    canvas.save();
    canvas.clipRect(Offset.zero & box);
    if (clear != null) canvas.saveLayer(Offset.zero & box, Paint());
    canvas.save();
    // Design coordinates: the right edge is x = 390.
    canvas.translate(box.width - 390, 0);
    switch (packId) {
      case 'tet':
        _tet(canvas);
      case 'noel':
        _noel(canvas);
      case 'new_year':
        _newYear(canvas);
      case 'trung_thu':
        _trungThu(canvas);
      case 'halloween':
        _halloween(canvas);
    }
    canvas.restore();
    if (clear != null) {
      canvas.drawCircle(
        clear,
        clearFeather,
        Paint()
          ..blendMode = BlendMode.dstOut
          ..shader = RadialGradient(
            colors: const [Color(0xFF000000), Color(0xFF000000), Color(0x00000000)],
            stops: const [0, clearRadius / clearFeather, 1],
          ).createShader(Rect.fromCircle(center: clear, radius: clearFeather)),
      );
      canvas.restore();
    }
    canvas.restore();
  }

  // ------------------------------------------------------------------ Tết
  void _tet(Canvas c) {
    final branch = Paint()
      ..color = _dark ? const Color(0xFF6B3A2A) : const Color(0xFF8A5A44)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round;
    c.drawPath(
      Path()
        ..moveTo(390, 6)
        ..cubicTo(350, 20, 320, 36, 262, 74)
        ..moveTo(330, 30)
        ..cubicTo(326, 42, 322, 50, 314, 56)
        ..moveTo(300, 48)
        ..cubicTo(296, 60, 280, 66, 270, 70),
      branch,
    );
    final petal = _dark ? const Color(0xFFF9A8C0) : const Color(0xFFF07FA6);
    final heart = _dark ? const Color(0xFFF2D06B) : const Color(0xFFD9A300);
    for (final (x, y, s) in const [(300.0, 30.0, 1.0), (314.0, 56.0, 0.7), (356.0, 22.0, 0.8), (276.0, 64.0, 0.55), (244.0, 84.0, 0.6)]) {
      blossom(c, Offset(x, y), s, petal, heart);
    }
    // Buds along the branch.
    final bud = Paint()..color = petal.withValues(alpha: 0.85);
    for (final (x, y) in const [(318.0, 38.0), (326.0, 44.0), (287.0, 57.0)]) {
      c.drawCircle(Offset(x, y), 2.6, bud);
    }
  }

  /// A five-petal apricot/peach blossom (design HomeTet).
  static void blossom(Canvas c, Offset at, double scale, Color petal, Color heart) {
    final p = Paint()..color = petal;
    for (final (dx, dy) in const [(0.0, -5.0), (4.8, -1.5), (3.0, 4.0), (-3.0, 4.0), (-4.8, -1.5)]) {
      c.drawCircle(at + Offset(dx, dy) * scale, 5 * scale, p);
    }
    c.drawCircle(at, 2.4 * scale, Paint()..color = heart);
  }

  // ------------------------------------------------------------------ Noel
  void _noel(Canvas c) {
    final string = Paint()
      ..color = _dark ? const Color(0xFF8C8470) : const Color(0xFFB5A27A)
      ..strokeWidth = 1.2;
    final balls = _dark ? const [Color(0xFFC0392B), Color(0xFFC9A45C), Color(0xFF2E7D5B)] : const [Color(0xFFB3261E), Color(0xFFC9A45C), Color(0xFF1F6B4A)];
    const hangs = [(250.0, 40.0, 10.0), (292.0, 62.0, 13.0), (336.0, 30.0, 8.0)];
    for (var i = 0; i < hangs.length; i++) {
      final (x, len, r) = hangs[i];
      c.drawLine(Offset(x, 0), Offset(x, len - r - 2), string);
      final centre = Offset(x, len);
      c.drawRRect(
        RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(x, len - r - 1), width: r * 0.6, height: 4), const Radius.circular(1)),
        Paint()..color = const Color(0xFFD9C08A),
      );
      c.drawCircle(centre, r, Paint()..color = balls[i]);
      c.drawArc(
        Rect.fromCircle(center: centre, radius: r * 0.68),
        math.pi * 1.05,
        math.pi * 0.42,
        false,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.45)
          ..style = PaintingStyle.stroke
          ..strokeWidth = r * 0.18
          ..strokeCap = StrokeCap.round,
      );
    }
    final spark = _dark ? const Color(0xFFF6E7B4) : const Color(0xFFC9A45C);
    for (final (x, y, s) in const [(222.0, 20.0, 5.0), (318.0, 90.0, 4.0), (262.0, 94.0, 3.2), (372.0, 14.0, 2.8)]) {
      sparkle(c, Offset(x, y), s, spark);
    }
  }

  /// A four-point sparkle.
  static void sparkle(Canvas c, Offset at, double r, Color color) {
    final p = Path()
      ..moveTo(at.dx, at.dy - r)
      ..quadraticBezierTo(at.dx, at.dy, at.dx + r, at.dy)
      ..quadraticBezierTo(at.dx, at.dy, at.dx, at.dy + r)
      ..quadraticBezierTo(at.dx, at.dy, at.dx - r, at.dy)
      ..quadraticBezierTo(at.dx, at.dy, at.dx, at.dy - r)
      ..close();
    c.drawPath(p, Paint()..color = color);
  }

  // ------------------------------------------------------------------ New Year
  void _newYear(Canvas c) {
    final gold = _dark ? const Color(0xFFF2D06B) : const Color(0xFFC9A45C);
    final green = _dark ? const Color(0xFF5CEB93) : const Color(0xFF11873A);
    final lilac = _dark ? const Color(0xFFB9A8F0) : const Color(0xFF6A56C9);
    burst(c, const Offset(286, 42), 28, gold, 14);
    burst(c, const Offset(232, 76), 16, green, 10);
    burst(c, const Offset(346, 16), 11, lilac, 8);
    sparkle(c, const Offset(214, 28), 4, gold);
    sparkle(c, const Offset(300, 100), 3, lilac);
  }

  /// A firework burst of [rays] rays with a dot at each tip.
  static void burst(Canvas c, Offset at, double r, Color color, int rays, {double t = 1, double alpha = 1}) {
    final line = Paint()
      ..color = color.withValues(alpha: alpha)
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    final dot = Paint()..color = color.withValues(alpha: alpha);
    for (var i = 0; i < rays; i++) {
      final a = i * 2 * math.pi / rays;
      final len = (i.isEven ? 1.0 : 0.78) * r * t;
      final d = Offset(math.cos(a), math.sin(a));
      c.drawLine(at + d * (len * 0.42), at + d * len, line);
      c.drawCircle(at + d * (len + 3), 1.4, dot);
    }
  }

  // ------------------------------------------------------------------ Trung thu
  void _trungThu(Canvas c) {
    const moon = Offset(284, 40);
    c.drawCircle(moon, 40, Paint()..color = const Color(0xFFFFD98A).withValues(alpha: _dark ? 0.10 : 0.22));
    c.drawCircle(
      moon,
      26,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.3, -0.35),
          colors: _dark ? const [Color(0xFFFFF3CC), Color(0xFFF2C14E)] : const [Color(0xFFFBD970), Color(0xFFE9A93A)],
        ).createShader(Rect.fromCircle(center: moon, radius: 26)),
    );
    final crater = Paint()..color = const Color(0xFF8A5A00).withValues(alpha: 0.12);
    c.drawCircle(moon + const Offset(-8, -6), 5, crater);
    c.drawCircle(moon + const Offset(9, 6), 3.5, crater);
    c.drawCircle(moon + const Offset(-2, 12), 2.5, crater);
    // Star lantern (đèn ông sao) on a string.
    const lx = 226.0;
    c.drawLine(
      const Offset(lx, 0),
      const Offset(lx, 38),
      Paint()
        ..color = (_dark ? const Color(0xFF8C8470) : const Color(0xFFB5A27A))
        ..strokeWidth = 1.2,
    );
    starLantern(c, const Offset(lx, 56), 18, _dark);
  }

  /// A five-point star lantern with a tassel.
  static void starLantern(Canvas c, Offset at, double r, bool dark) {
    c.drawCircle(at, r * 1.35, Paint()..color = const Color(0xFFFFB86B).withValues(alpha: dark ? 0.16 : 0.18));
    final star = starPath(at, r, r * 0.45);
    c.drawPath(star, Paint()..color = const Color(0xFFE5533A));
    c.drawPath(
      star,
      Paint()
        ..color = const Color(0xFFFFD27A)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..strokeJoin = StrokeJoin.round,
    );
    c.drawCircle(at, r * 0.22, Paint()..color = const Color(0xFFFFE7A3));
    final tassel = Paint()
      ..color = dark ? const Color(0xFFF2C14E) : const Color(0xFFD9A300)
      ..strokeWidth = 1.3
      ..strokeCap = StrokeCap.round;
    for (final dx in const [-2.5, 0.0, 2.5]) {
      c.drawLine(at + Offset(dx, r * 0.95), at + Offset(dx * 1.4, r * 1.6), tassel);
    }
  }

  static Path starPath(Offset at, double outer, double inner) {
    final p = Path();
    for (var i = 0; i < 10; i++) {
      final a = -math.pi / 2 + i * math.pi / 5;
      final r = i.isEven ? outer : inner;
      final pt = at + Offset(math.cos(a), math.sin(a)) * r;
      i == 0 ? p.moveTo(pt.dx, pt.dy) : p.lineTo(pt.dx, pt.dy);
    }
    return p..close();
  }

  // ------------------------------------------------------------------ Halloween
  void _halloween(Canvas c) {
    const m = Offset(284, 38);
    c.drawCircle(m, 36, Paint()..color = const Color(0xFFFFC48A).withValues(alpha: _dark ? 0.08 : 0.16));
    c.drawPath(crescent(m, 24), Paint()..color = _dark ? const Color(0xFFFFC48A) : const Color(0xFFE88A2E));
    final batColor = _dark ? const Color(0xFF9A7CC0) : const Color(0xFF3A1F4D);
    bat(c, const Offset(232, 30), 1, batColor);
    bat(c, const Offset(254, 80), 0.7, batColor);
    bat(c, const Offset(312, 102), 0.5, batColor);
  }

  static Path crescent(Offset at, double r) => Path.combine(
    PathOperation.difference,
    Path()..addOval(Rect.fromCircle(center: at, radius: r)),
    Path()..addOval(Rect.fromCircle(center: at + Offset(r * 0.42, -r * 0.28), radius: r * 0.84)),
  );

  /// A bat silhouette, [flap] 1 = wings up, 0 = wings level.
  static void bat(Canvas c, Offset at, double scale, Color color, {double flap = 1}) {
    final wing = Path()
      ..moveTo(0, -1)
      ..cubicTo(4, -6 * flap - 1, 10, -8 * flap, 17, -5 * flap)
      ..cubicTo(14, -2 * flap, 14, 1, 15, 4)
      ..cubicTo(11, 1.5, 9, 2.5, 7, 5)
      ..cubicTo(5, 2.5, 3, 3, 1.5, 4.5)
      ..close();
    final body = Path()
      ..addOval(Rect.fromCenter(center: const Offset(0, 1.5), width: 5, height: 8))
      ..moveTo(-2.2, -2)
      ..lineTo(-1.6, -5.2)
      ..lineTo(-0.4, -2.6)
      ..moveTo(2.2, -2)
      ..lineTo(1.6, -5.2)
      ..lineTo(0.4, -2.6);
    final p = Paint()..color = color;
    c.save();
    c.translate(at.dx, at.dy);
    c.scale(scale);
    c.drawPath(wing, p);
    c.scale(-1, 1);
    c.drawPath(wing, p);
    c.drawPath(body, p);
    c.restore();
  }

  @override
  bool shouldRepaint(SeasonalArtPainter old) => old.packId != packId || old.brightness != brightness || old.clear != clear;
}

/// The pack's emblem on the playlist banner badge.
class SeasonalEmblemPainter extends CustomPainter {
  const SeasonalEmblemPainter({required this.packId, required this.color, required this.fill});
  final String packId;
  final Color color, fill;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2;
    switch (packId) {
      case 'tet':
        SeasonalArtPainter.blossom(canvas, c, r / 15, color, fill == color ? Colors.white : Color.lerp(color, fill, 0.55)!);
      case 'noel':
        final p = Paint()
          ..color = color
          ..strokeWidth = r * 0.13
          ..strokeCap = StrokeCap.round;
        for (var i = 0; i < 6; i++) {
          final a = i * math.pi / 3;
          final d = Offset(math.cos(a), math.sin(a));
          canvas.drawLine(c, c + d * r * 0.8, p);
          final b = c + d * r * 0.5;
          for (final s in const [-1.0, 1.0]) {
            final a2 = a + s * math.pi / 4;
            canvas.drawLine(b, b + Offset(math.cos(a2), math.sin(a2)) * r * 0.26, p);
          }
        }
      case 'new_year':
        SeasonalArtPainter.sparkle(canvas, c + Offset(-r * 0.12, r * 0.08), r * 0.72, color);
        SeasonalArtPainter.sparkle(canvas, c + Offset(r * 0.52, -r * 0.5), r * 0.26, color);
      case 'trung_thu':
        canvas.drawPath(SeasonalArtPainter.starPath(c, r * 0.8, r * 0.36), Paint()..color = color);
      case 'halloween':
        canvas.drawPath(SeasonalArtPainter.crescent(c + Offset(-r * 0.1, 0), r * 0.72), Paint()..color = color);
        SeasonalArtPainter.sparkle(canvas, c + Offset(r * 0.5, -r * 0.45), r * 0.2, color);
    }
  }

  @override
  bool shouldRepaint(SeasonalEmblemPainter old) => old.packId != packId || old.color != color || old.fill != fill;
}
