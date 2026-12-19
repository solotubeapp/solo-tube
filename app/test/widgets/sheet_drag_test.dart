import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/theme/app_theme.dart';
import 'package:solo_tube/widgets/sheet_or_panel.dart';

Future<void> _open(WidgetTester t) async {
  t.view.physicalSize = const Size(390 * 3, 844 * 3);
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.dark),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showSheetOrPanel<void>(
              context: context,
              panel: (_) => false,
              builder: (_) => const SizedBox(height: 300, child: Center(child: Text('sheet body'))),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('open'));
  await t.pumpAndSettle();
  expect(find.text('sheet body'), findsOneWidget);
}

double _top(WidgetTester t) => t.getTopLeft(find.text('sheet body')).dy;

void main() {
  testWidgets('a short slow drag lets the sheet spring back', (t) async {
    await _open(t);
    final top = _top(t);
    final g = await t.startGesture(t.getCenter(find.text('sheet body')));
    await g.moveBy(const Offset(0, 20));
    await g.moveBy(const Offset(0, 40));
    await t.pump();
    expect(_top(t), greaterThan(top), reason: 'the sheet follows the finger');
    await t.pump(const Duration(seconds: 1)); // no speed left
    await g.up();
    await t.pumpAndSettle();
    expect(_top(t), top);
  });

  testWidgets('a drag past a third of the sheet closes it', (t) async {
    await _open(t);
    final g = await t.startGesture(t.getCenter(find.text('sheet body')));
    for (var i = 0; i < 10; i++) {
      await g.moveBy(const Offset(0, 20));
    }
    await t.pump(const Duration(seconds: 1));
    await g.up();
    await t.pumpAndSettle();
    expect(find.text('sheet body'), findsNothing);
  });

  testWidgets('a quick flick down closes it', (t) async {
    await _open(t);
    await t.fling(find.text('sheet body'), const Offset(0, 60), 1500);
    await t.pumpAndSettle();
    expect(find.text('sheet body'), findsNothing);
  });

  testWidgets('a drag the system cancels puts the sheet back', (t) async {
    await _open(t);
    final top = _top(t);
    final g = await t.startGesture(t.getCenter(find.text('sheet body')));
    await g.moveBy(const Offset(0, 20));
    await g.moveBy(const Offset(0, 40));
    await t.pump();
    await g.cancel();
    await t.pumpAndSettle();
    expect(_top(t), top);
  });
}
