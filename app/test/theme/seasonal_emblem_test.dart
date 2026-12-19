import 'dart:ui';

import 'package:material_ui/material_ui.dart' show Colors;
import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/theme/seasonal_art.dart';

/// Counts what a painter draws, by call name.
class _CountingCanvas implements Canvas {
  final calls = <String, int>{};
  final colors = <Color>[];
  @override
  dynamic noSuchMethod(Invocation i) {
    final name = i.memberName.toString().replaceAll(RegExp(r'Symbol\("|"\)'), '');
    calls[name] = (calls[name] ?? 0) + 1;
    for (final a in i.positionalArguments) {
      if (a is Paint) colors.add(a.color);
    }
    return null;
  }
}

Map<String, int> draw(String pack, {Color color = const Color(0xFF123456), Color fill = const Color(0xFFFFFFFF)}) {
  final c = _CountingCanvas();
  SeasonalEmblemPainter(packId: pack, color: color, fill: fill).paint(c, const Size(40, 40));
  return c.calls;
}

void main() {
  test('each pack draws its own emblem', () {
    expect(draw('tet'), {'drawCircle': 6}, reason: 'five petals and a heart');
    expect(draw('noel'), {'drawLine': 18}, reason: 'six spokes, each with two side strokes');
    expect(draw('new_year'), {'drawPath': 2}, reason: 'two sparkles');
    expect(draw('trung_thu'), {'drawPath': 1}, reason: 'a star');
    expect(draw('halloween'), {'drawPath': 2}, reason: 'a crescent and a sparkle');
    expect(draw('unknown'), isEmpty);
  });

  test('the Tet heart is white on a badge the petal colour fills, else a mix of both', () {
    const ink = Color(0xFFCC0000);
    final same = _CountingCanvas();
    const SeasonalEmblemPainter(packId: 'tet', color: ink, fill: ink).paint(same, const Size(30, 30));
    expect(same.colors.last, Colors.white);
    final other = _CountingCanvas();
    const SeasonalEmblemPainter(packId: 'tet', color: ink, fill: Color(0xFF0000CC)).paint(other, const Size(30, 30));
    expect(other.colors.last, isSameColorAs(Color.lerp(ink, const Color(0xFF0000CC), 0.55)!));
  });

  test('repaints only when the pack or a colour changes', () {
    const a = SeasonalEmblemPainter(packId: 'tet', color: Colors.red, fill: Colors.white);
    expect(a.shouldRepaint(const SeasonalEmblemPainter(packId: 'tet', color: Colors.red, fill: Colors.white)), isFalse);
    expect(a.shouldRepaint(const SeasonalEmblemPainter(packId: 'noel', color: Colors.red, fill: Colors.white)), isTrue);
    expect(a.shouldRepaint(const SeasonalEmblemPainter(packId: 'tet', color: Colors.blue, fill: Colors.white)), isTrue);
    expect(a.shouldRepaint(const SeasonalEmblemPainter(packId: 'tet', color: Colors.red, fill: Colors.black)), isTrue);
  });
}
