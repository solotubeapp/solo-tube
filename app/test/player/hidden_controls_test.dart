import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/features/player/hidden_controls.dart';

void main() {
  Future<List<String>> pump(WidgetTester t, HiddenControlsLayout layout, {bool playing = true, List<String>? log}) async {
    final calls = log ?? <String>[];
    var taps = 0;
    await t.pumpWidget(
      MaterialApp(
        home: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => taps++,
          child: SizedBox(
            width: 390,
            height: 220,
            child: HiddenPlayerControls(
              playing: playing,
              layout: layout,
              onPlayPause: () => calls.add('playPause'),
              onFullscreen: () => calls.add('fullscreen'),
              onExitFullscreen: () => calls.add('exit'),
            ),
          ),
        ),
      ),
    );
    // A finger tap goes through to the video (which shows the controls).
    await t.tapAt(t.getCenter(find.byType(HiddenPlayerControls)));
    expect(taps, 1);
    return calls;
  }

  testWidgets('portrait: Pause and Fullscreen stay in the accessibility tree while hidden', (t) async {
    final handle = t.ensureSemantics();
    final calls = await pump(t, HiddenControlsLayout.portrait);
    expect(calls, isEmpty, reason: 'invisible to fingers');
    final pause = find.bySemanticsLabel('Pause');
    expect(pause, findsOneWidget);
    expect(t.getSemantics(pause).getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    t.semantics.tap(find.semantics.byLabel('Pause'));
    t.semantics.tap(find.semantics.byLabel('Fullscreen'));
    expect(calls, ['playPause', 'fullscreen']);
    handle.dispose();
  });

  testWidgets('fullscreen: Exit fullscreen and Play are reachable', (t) async {
    final handle = t.ensureSemantics();
    final calls = await pump(t, HiddenControlsLayout.fullscreen, playing: false);
    t.semantics.tap(find.semantics.byLabel('Exit fullscreen'));
    t.semantics.tap(find.semantics.byLabel('Play'));
    expect(calls, ['exit', 'playPause']);
    expect(find.bySemanticsLabel('Fullscreen'), findsNothing);
    handle.dispose();
  });

  testWidgets('portrait web fullscreen: Exit fullscreen too', (t) async {
    final handle = t.ensureSemantics();
    await pump(t, HiddenControlsLayout.compactFullscreen);
    expect(find.bySemanticsLabel('Exit fullscreen'), findsOneWidget);
    expect(t.getRect(find.bySemanticsLabel('Exit fullscreen')).height, greaterThanOrEqualTo(44));
    handle.dispose();
  });
}
