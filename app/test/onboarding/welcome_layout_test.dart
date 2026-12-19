import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/features/onboarding/welcome_screen.dart';
import 'package:solo_tube/theme/app_theme.dart';

import '../support/harness.dart' show loadFonts;

/// QA round 4 #8: on short phones the story ran under the buttons with no sign that
/// it scrolls, and the demo word card's meaning ran off the card on iPhone SE.
/// QA round 5, iPhone L6: at 320x568 the word card covered the demo subtitle.
void main() {
  Future<void> pump(WidgetTester t, Size size) async {
    await t.runAsync(loadFonts);
    t.view.physicalSize = size * 3;
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(theme: buildTheme(Brightness.dark), home: const WelcomeScreen()));
    await t.pumpAndSettle();
  }

  double fade(WidgetTester t) => t.widget<AnimatedOpacity>(find.byKey(const ValueKey('more-below-fade'))).opacity;

  for (final size in const [Size(320, 568), Size(393, 659), Size(390, 844)]) {
    testWidgets('${size.width.toInt()}x${size.height.toInt()}: nothing overflows, the word card stays inside the player', (t) async {
      await pump(t, size);
      expect(t.takeException(), isNull);
      final meaning = t.getRect(find.text('quãng đường đi làm hằng ngày'));
      expect(meaning.right, lessThanOrEqualTo(size.width - 24), reason: 'inside the demo player');
      // QA round 5, iPhone L6: the popup hid most of the demo subtitle at 320x568.
      final popup = t.getRect(find.byKey(const ValueKey('demo-word-popup')));
      final subtitle = t.getRect(find.textContaining('costs more than my lunch'));
      expect(popup.bottom, lessThanOrEqualTo(subtitle.top), reason: 'the word popup leaves the subtitle readable');
      expect(popup.top, greaterThanOrEqualTo(t.getRect(find.text('B1 · Just right')).bottom), reason: 'and the level badge');
      final buttons = t.getRect(find.text('Get started')).top;
      final body = find.textContaining('Tap any word');
      final cut = t.getRect(body).bottom > buttons - 4;
      expect(fade(t), cut ? 1 : 0, reason: 'text under the fold fades out (and only then)');
      if (cut) {
        await t.drag(find.byType(SingleChildScrollView), const Offset(0, -400));
        await t.pumpAndSettle();
        expect(fade(t), 0, reason: 'scrolled to the end');
      }
    });
  }

  testWidgets('iPhone 15 in Safari: the whole story fits above the buttons', (t) async {
    await pump(t, const Size(393, 659));
    expect(t.getRect(find.textContaining('Tap any word')).bottom, lessThanOrEqualTo(t.getRect(find.text('Get started')).top));
  });

  for (final size in const [Size(320, 568), Size(320, 658), Size(360, 640)]) {
    testWidgets('${size.width.toInt()}x${size.height.toInt()} at 130%: the word card clears the badge and the subtitle (QA round 8 Android)', (t) async {
      t.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await pump(t, size);
      expect(t.takeException(), isNull);
      final popup = t.getRect(find.byKey(const ValueKey('demo-word-popup')));
      final save = t.getRect(find.text('+ Save word'));
      final subtitle = t.getRect(find.textContaining('costs more than my lunch'));
      expect(save.bottom, lessThanOrEqualTo(subtitle.top), reason: '"+ Save word" clear of the sentence');
      expect(popup.bottom, lessThanOrEqualTo(subtitle.top));
      expect(popup.top, greaterThanOrEqualTo(t.getRect(find.text('B1 · Just right')).bottom));
    });
  }
}
