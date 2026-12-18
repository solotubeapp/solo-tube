import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/features/player/subtitle_band.dart';

void main() {
  testWidgets('a tapped subtitle word reports which occurrence it is', (t) async {
    final taps = <(String, String, int)>[];
    const line = 'Singapore is a tiny country, a city.';
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BilingualLine(en: line, tr: '', showEn: true, showTr: false, onWord: (w, l, i) => taps.add((w, l, i))),
        ),
      ),
    );
    final text = t.widget<RichText>(find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == line));
    text.text.visitChildren((s) {
      if (s is TextSpan && s.text == 'a') (s.recognizer! as TapGestureRecognizer).onTap!();
      return true;
    });
    expect(taps, [('a', line, 2), ('a', line, 5)]);
    expect(tokenize(line)[5].text, 'a');
  });
}
