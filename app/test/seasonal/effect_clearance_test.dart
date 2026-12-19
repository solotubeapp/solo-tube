import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/features/seasonal/seasonal_effects.dart';
import 'package:solo_tube/theme/seasonal.dart';

/// Review #24: seasonal particles keep off the logo and the tab chips.
void main() {
  const logo = Rect.fromLTWH(16, 20, 140, 40);

  SeasonalEffectPainter painter(SeasonalEffect e, {List<Rect> clear = const [logo], double t = 3}) =>
      SeasonalEffectPainter(effect: e, dark: true, time: ValueNotifier(t), runFor: 24, keepClear: () => clear);

  void paintOnce(SeasonalEffectPainter p) {
    final recorder = ui.PictureRecorder();
    p.paint(Canvas(recorder), const Size(390, 260));
    recorder.endRecording().dispose();
  }

  test('a particle on or next to the logo is invisible; far away it is fully drawn', () {
    final p = painter(SeasonalEffect.lanterns);
    paintOnce(p); // reads the areas to keep clear
    expect(p.clearance(logo.center), 0);
    expect(p.clearance(Offset(logo.right + 4, logo.center.dy)), 0, reason: 'inside the margin');
    expect(p.clearance(Offset(logo.right + 15, logo.center.dy)), inExclusiveRange(0, 1), reason: 'fading');
    expect(p.clearance(const Offset(300, 200)), 1);
    expect(p.clearance(Offset(logo.right + 20, logo.center.dy), 14), 0, reason: 'a big particle (a bat) keeps further away');
  });

  test('no areas: everything is drawn', () {
    final p = painter(SeasonalEffect.snow, clear: const []);
    paintOnce(p);
    expect(p.clearance(logo.center), 1);
  });

  test('every effect paints with areas to keep clear', () {
    for (final e in SeasonalEffect.values) {
      paintOnce(painter(e));
    }
  });

  testWidgets('the layer finds the kept-clear widgets where they are laid out', (tester) async {
    final key = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              Positioned.fill(child: SeasonalEffectLayer(effect: SeasonalEffect.snow, brightness: Brightness.dark, keepClear: [key])),
              Positioned(left: 30, top: 40, child: SizedBox(key: key, width: 120, height: 30)),
            ],
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 2));
    final paint = tester.widget<CustomPaint>(find.descendant(of: find.byType(SeasonalEffectLayer), matching: find.byType(CustomPaint)));
    final p = paint.painter! as SeasonalEffectPainter;
    expect(p.keepClear!(), [const Rect.fromLTWH(30, 40, 120, 30)]);
    await tester.pump(const Duration(seconds: 30)); // let the run end
  });
}
