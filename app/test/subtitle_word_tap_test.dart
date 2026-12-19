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

  testWidgets('numbers and lone punctuation are not tappable, and nothing is without a tap handler', (t) async {
    const line = 'It costs 5 dollars — really';
    Map<String, bool> tappable() {
      final text = t.widget<RichText>(find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == line));
      final out = <String, bool>{};
      text.text.visitChildren((s) {
        if (s is TextSpan && s.text != null && s.text != ' ') out[s.text!] = s.recognizer != null;
        return true;
      });
      return out;
    }

    Widget band({void Function(String, String, int)? onWord}) => MaterialApp(
      home: Scaffold(body: BilingualLine(en: line, tr: '', showEn: true, showTr: false, onWord: onWord)),
    );
    await t.pumpWidget(band(onWord: (_, _, _) {}));
    expect(tappable(), {'It': true, 'costs': true, '5': false, 'dollars': true, '—': false, 'really': true});
    await t.pumpWidget(band());
    expect(tappable().values, everyElement(isFalse));
    expect(tappable().keys, ['It', 'costs', '5', 'dollars', '—', 'really']);
  });
}
