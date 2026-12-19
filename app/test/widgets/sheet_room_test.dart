import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/theme/app_theme.dart';
import 'package:solo_tube/widgets/sheets.dart';

/// [SheetRoom]: on a tablet the player's word sheet stays below the subtitle line
/// with the tapped word (QA round 5 iPad H3), and sheets opened from it keep that.
void main() {
  Future<void> pumpApp(WidgetTester t, Widget home, {double keyboard = 0}) async {
    t.view.physicalSize = const Size(820, 1180);
    t.view.devicePixelRatio = 1;
    t.view.viewInsets = FakeViewPadding(bottom: keyboard);
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(theme: buildTheme(Brightness.dark), home: home));
  }

  double? limited;
  Widget probe(double height) => Builder(
    builder: (context) {
      limited = SheetRoom.limit(context, height);
      return const SizedBox();
    },
  );

  group('SheetRoom.limit', () {
    testWidgets('without a room the height stands', (t) async {
      await pumpApp(t, probe(700));
      expect(limited, 700);
    });

    testWidgets('a room caps the height', (t) async {
      await pumpApp(t, SheetRoom(maxHeight: 400, child: probe(700)));
      expect(limited, 400);
      await pumpApp(t, SheetRoom(maxHeight: 400, child: probe(300)));
      expect(limited, 300, reason: 'a shorter sheet is not stretched');
    });

    testWidgets('a room too small to use is not kept', (t) async {
      await pumpApp(t, SheetRoom(maxHeight: 120, child: probe(700)));
      expect(limited, SheetRoom.minHeight);
    });

    testWidgets('the keyboard lifts the room: the text field needs the height', (t) async {
      await pumpApp(t, SheetRoom(maxHeight: 400, child: probe(700)), keyboard: 300);
      expect(limited, 700);
    });

    testWidgets('a new room is told to the sheet', (t) async {
      await pumpApp(t, SheetRoom(maxHeight: 400, child: probe(700)));
      await pumpApp(t, SheetRoom(maxHeight: 500, child: probe(700)));
      expect(limited, 500);
    });
  });

  group('sheets keep the room', () {
    testWidgets('SheetSurface fits the room', (t) async {
      await pumpApp(
        t,
        const Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: SheetRoom(maxHeight: 360, child: SheetSurface(child: SizedBox(height: 2000))),
          ),
        ),
      );
      expect(t.getSize(find.byType(SheetSurface)).height, 360);
    });

    testWidgets('a sheet opened from a sheet in a room gets the same room', (t) async {
      await pumpApp(
        t,
        Scaffold(
          body: SheetRoom(
            maxHeight: 360,
            child: Builder(
              builder: (context) => TextButton(
                onPressed: () => showAppSheet<void>(
                  context: context,
                  builder: (_) => const SheetSurface(key: ValueKey('second'), child: SizedBox(height: 2000)),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      expect(t.getSize(find.byKey(const ValueKey('second'))).height, 360);
    });

    testWidgets('a sheet opened from a sheet whose room follows the screen follows it too', (t) async {
      final room = ValueNotifier<double?>(360);
      addTearDown(room.dispose);
      await pumpApp(
        t,
        Scaffold(
          body: LiveSheetRoom(
            room: room,
            child: Builder(
              builder: (context) => TextButton(
                onPressed: () => showAppSheet<void>(
                  context: context,
                  builder: (_) => const SheetSurface(key: ValueKey('second'), child: SizedBox(height: 2000)),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      expect(t.getSize(find.byKey(const ValueKey('second'))).height, 360);
      room.value = 500; // the screen turned: the subtitle line moved
      await t.pump();
      expect(t.getSize(find.byKey(const ValueKey('second'))).height, 500, reason: 'the open sheet follows');
      room.value = null;
      await t.pump();
      expect(t.getSize(find.byKey(const ValueKey('second'))).height, 1180 * 0.9, reason: 'no room: its own height');
    });

    testWidgets('without a room the sheet uses its own height', (t) async {
      late BuildContext inner;
      await pumpApp(
        t,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAppSheet<void>(
                context: context,
                builder: (c) {
                  inner = c;
                  return const SheetSurface(key: ValueKey('sheet'), child: SizedBox(height: 2000));
                },
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      expect(SheetRoom.maybeOf(inner), isNull);
      expect(t.getSize(find.byKey(const ValueKey('sheet'))).height, 1180 * 0.9);
    });
  });
}
