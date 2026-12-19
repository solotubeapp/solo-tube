import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/core/app_frame.dart';
import 'package:solo_tube/features/player/player_screen.dart';
import 'package:solo_tube/widgets/tap_target.dart';

import '../support/player_harness.dart';
import '../support/touch_area.dart';

/// QA round 6 (iPhone L2, iPad L5, Android L4): the player's small controls answer
/// touches over a full-size area (44 pt on iOS, 48 dp on Android) where the screen
/// has room.
void main() {
  tearDown(() {
    AppFrame.fullWindow.reset();
    AppFrame.modals.reset();
  });

  Finder target(String label) => find.byWidgetPredicate((w) => w is TapTarget && w.label == label);

  const row = ['Previous sentence', 'Playback speed', 'English subtitles', 'Vietnamese subtitles', 'Loop this sentence', 'Next sentence'];

  /// The chip drawn for [label]: the Material inside its touch area.
  Rect drawn(WidgetTester t, String label) => t.getRect(find.descendant(of: target(label), matching: find.byType(Material)).first);

  test('control row: full-size targets where seven fit, Auto-pause keeps its label on an iPhone 15 and a Pixel 7', () {
    // The row is the width less 13.5 each side (16 to the drawn chips).
    expect(controlRowTapWidth(390 - 27, 44), 44);
    expect(controlRowTapWidth(412 - 27, 48), 48);
    expect(controlRowTapWidth(320 - 27, 44), closeTo(41.86, 0.01));
    expect(autoPauseIconOnly(390 - 27 - 6 * 44, TextScaler.noScaling), isFalse, reason: 'iPhone 15');
    expect(autoPauseIconOnly(412 - 27 - 6 * 48, TextScaler.noScaling), isFalse, reason: 'Pixel 7');
  });

  testWidgets('Pixel 7: every chip of the control row is full size to touch, still 36 to look at, Auto-pause keeps its label', (t) async {
    // The tests' theme is Android's (48 dp targets).
    const width = 412.0;
    final h = await pumpPlayer(t, view: const Size(width, 860), screen: width);
    await h.at(5);
    for (final label in [...row, 'Auto-pause after each sentence']) {
      final area = t.getRect(target(label));
      expect(area.width, greaterThanOrEqualTo(minTouch), reason: label);
      expect(area.height, greaterThanOrEqualTo(minTouch), reason: label);
      expect(drawn(t, label).height, 36, reason: label);
      // The row's first and last chips keep to the page's edges: their areas reach
      // inwards instead of around them.
      final edge = label == 'Previous sentence' || label == 'Next sentence';
      expectTouchArea(t, find.descendant(of: target(label), matching: find.byType(Material)).first, target(label), wide: !edge, reason: label);
    }
    expect(drawn(t, 'Previous sentence').width, 36);
    // The chips still line up with the page (16) and keep their 5 px gaps at least.
    expect(drawn(t, 'Previous sentence').left, 16);
    expect(drawn(t, 'Next sentence').right, width - 16);
    final order = [...row.take(5), 'Auto-pause after each sentence', 'Next sentence'];
    for (var i = 1; i < order.length; i++) {
      expect(drawn(t, order[i]).left - drawn(t, order[i - 1]).right, greaterThanOrEqualTo(5), reason: '${order[i - 1]} | ${order[i]}');
      expect(t.getRect(target(order[i])).overlaps(t.getRect(target(order[i - 1]))), isFalse);
    }
    expect(find.text('Auto-pause'), findsOneWidget, reason: 'the label still fits');
    await closePlayer(t);
  });

  testWidgets('320 pt phone: the row fits, each chip as wide to touch as the row allows', (t) async {
    // (Below the full size here: seven targets of 44 don't fit in 293 pt.)
    final h = await pumpPlayer(t, view: const Size(320, 568), screen: 320);
    await h.at(5);
    expect(t.takeException(), isNull);
    for (final label in row) {
      expect(t.getRect(target(label)).width, greaterThanOrEqualTo((320 - 27) / 7 - 0.01), reason: label);
      expect(t.getRect(target(label)).right, lessThanOrEqualTo(320 - 13.5 + 0.01), reason: label);
    }
    await closePlayer(t);
  });

  testWidgets('Follow: a 34 pt pill with a full-size touch area', (t) async {
    final h = await pumpPlayer(t);
    await h.at(5);
    final pill = find.widgetWithText(FilledButton, 'Follow');
    expect(pill, findsOneWidget);
    expect(t.getSize(pill).height, 34);
    final area = find.ancestor(of: pill, matching: find.byType(TapTarget)).first;
    expect(t.getSize(area).height, greaterThanOrEqualTo(minTouch));
    expectTouchArea(t, pill, find.descendant(of: area, matching: find.byType(GestureDetector)).first, reason: 'Follow');
    await closePlayer(t);
  }, variant: phones);

  testWidgets('portrait fullscreen: Exit, EN and VI are 44 pt to touch', (t) async {
    final web = FakeWebFullscreen();
    final h = await pumpPlayer(t, web: web);
    await h.at(5);
    await tapOverVideo(t, find.bySemanticsLabel('Fullscreen'));
    for (final label in ['EN subtitles', 'VI subtitles']) {
      final area = t.getRect(target(label));
      expect(area.width, greaterThanOrEqualTo(minTouch), reason: label);
      expect(area.height, greaterThanOrEqualTo(minTouch), reason: label);
    }
    expect(t.getSize(find.bySemanticsLabel('Exit fullscreen')).width, greaterThanOrEqualTo(44));
    expect(t.getSize(find.bySemanticsLabel('Exit fullscreen')).height, greaterThanOrEqualTo(44));
    await closePlayer(t);
  }, variant: phones);
}
