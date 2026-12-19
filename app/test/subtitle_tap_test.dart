import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/features/player/subtitle_band.dart';

void main() {
  testWidgets('a word tap survives rebuilds between finger down and up', (t) async {
    final taps = <String>[];
    var tick = 0;
    late StateSetter rebuild;
    await t.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (ctx, set) {
            rebuild = set;
            return Center(
              // A new callback every build, like the player's per-tick rebuilds.
              child: BilingualLine(
                key: const ValueKey('line'),
                en: 'Hello world',
                tr: 'Xin chào $tick',
                showEn: true,
                showTr: true,
                onWord: (w, line, _) => taps.add('$w|$line'),
              ),
            );
          },
        ),
      ),
    );
    final r = t.getRect(find.byType(RichText).first);
    final g = await t.startGesture(Offset(r.left + 8, r.center.dy));
    rebuild(() => tick++);
    await t.pump();
    rebuild(() => tick++);
    await t.pump();
    await g.up();
    await t.pump();
    expect(taps, ['Hello|Hello world']);
  });
}
