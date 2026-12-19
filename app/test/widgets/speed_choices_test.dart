import 'dart:ui' show CheckedState;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/widgets/sheets.dart';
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

  test('chips in a sheet kept under a subtitle line with less room than the list needs (QA round 7 iPad M1)', () {
    expect(SpeedChoices.compactFor(const Size(1024, 768), room: 318), isTrue);
    expect(SpeedChoices.compactFor(const Size(1024, 768), room: speedListHeight), isFalse);
    expect(SpeedChoices.compactFor(const Size(820, 1180), room: 600), isFalse);
    expect(SpeedChoices.compactFor(const Size(820, 1180)), isFalse);
  });

  Future<List<double>> pump(WidgetTester tester, Size size, {double? room}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final picked = <double>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SheetRoom(
            maxHeight: room,
            child: SpeedChoices(current: 1.25, onPick: picked.add, textColor: Colors.white, checkColor: Colors.green),
          ),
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

  /// What a screen reader hears for the choice labelled [label].
  void expectRadio(WidgetTester tester, String label, {required bool checked}) {
    final flags = tester.getSemantics(find.text(label)).flagsCollection;
    expect(flags.isInMutuallyExclusiveGroup, isTrue, reason: label);
    expect(flags.isChecked, checked ? CheckedState.isTrue : CheckedState.isFalse, reason: label);
  }

  testWidgets('rows are radio buttons, the current speed checked (QA round 7 iPhone L8)', (tester) async {
    final handle = tester.ensureSemantics();
    await pump(tester, const Size(390, 844));
    expectRadio(tester, '1.25x', checked: true);
    for (final label in ['0.5x', '0.75x', 'Normal (1x)', '1.5x', '2x']) {
      expectRadio(tester, label, checked: false);
    }
    handle.dispose();
  });

  testWidgets('chips are radio buttons too', (tester) async {
    final handle = tester.ensureSemantics();
    final picked = await pump(tester, const Size(1024, 768), room: 300);
    expect(find.byType(ChoiceChip), findsNWidgets(6), reason: 'little room: chips');
    expectRadio(tester, '1.25x', checked: true);
    expectRadio(tester, '2x', checked: false);
    tester.semantics.tap(find.semantics.byLabel('2x'));
    expect(picked, [2.0]);
    handle.dispose();
  });
}
