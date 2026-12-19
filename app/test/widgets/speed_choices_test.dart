import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/widgets/speed_choices.dart';

void main() {
  test('formatRate drops a whole number\'s decimals', () {
    expect([for (final r in playbackRates) formatRate(r)], ['0.5', '0.75', '1', '1.25', '1.5', '2']);
  });

  test('chips on a window shorter than 520, a list otherwise', () {
    expect(SpeedChoices.compactFor(const Size(844, 390)), isTrue);
    expect(SpeedChoices.compactFor(const Size(1180, 519)), isTrue);
    expect(SpeedChoices.compactFor(const Size(390, 844)), isFalse);
    expect(SpeedChoices.compactFor(const Size(1180, 820)), isFalse);
  });

  Future<List<double>> pump(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final picked = <double>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SpeedChoices(current: 1.25, onPick: picked.add, textColor: Colors.white, checkColor: Colors.green),
        ),
      ),
    );
    return picked;
  }

  testWidgets('upright: rows, "Normal (1x)", a check on the current speed', (tester) async {
    final picked = await pump(tester, const Size(390, 844));
    expect(find.byType(ListTile), findsNWidgets(6));
    expect(find.text('Normal (1x)'), findsOneWidget);
    expect(find.descendant(of: find.widgetWithText(ListTile, '1.25x'), matching: find.byIcon(Icons.check_rounded)), findsOneWidget);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    await tester.tap(find.text('0.5x'));
    expect(picked, [0.5]);
  });

  testWidgets('short window: chips, the current one selected', (tester) async {
    final picked = await pump(tester, const Size(844, 390));
    expect(find.byType(ListTile), findsNothing);
    expect(find.byType(ChoiceChip), findsNWidgets(6));
    final chips = tester.widgetList<ChoiceChip>(find.byType(ChoiceChip)).toList();
    expect([for (final c in chips) c.selected], [false, false, false, true, false, false]);
    await tester.tap(find.text('2x'));
    expect(picked, [2.0]);
  });
}
