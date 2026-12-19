import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/core/site_links.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/features/onboarding/topics_screen.dart';
import 'package:solo_tube/features/profile/settings_screen.dart';
import 'package:solo_tube/features/seasonal/seasonal_controller.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/theme/app_theme.dart';

import 'support/fakes.dart';
import 'support/harness.dart';

/// QA round 6 Android N4: at 130% text on a 320 dp phone, Settings row titles and
/// onboarding topic names wrapped inside words ("Subscriptio/n", "Busines/s").
void main() {
  /// Every word of [text] sits on one line: a word split by a line break gives a
  /// selection box on each of the two lines.
  void expectWordsWhole(WidgetTester tester, Finder text) {
    expect(text, findsOneWidget);
    final paragraph = tester.renderObject<RenderParagraph>(text);
    final s = paragraph.text.toPlainText();
    for (final m in RegExp(r'\S+').allMatches(s)) {
      final boxes = paragraph.getBoxesForSelection(TextSelection(baseOffset: m.start, extentOffset: m.end));
      final lines = boxes.map((b) => b.top.round()).toSet();
      expect(lines, hasLength(1), reason: '"${m.group(0)}" in "$s" is broken across lines');
    }
    expect(paragraph.didExceedMaxLines, isFalse, reason: '"$s" is cut off');
  }

  Future<void> big(WidgetTester tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  group('TopicGridLayout', () {
    test('two columns at normal text, one at 130% on a 320 or 360 dp list', () {
      expect(TopicGridLayout.of(390 - 48, TextScaler.noScaling).columns, 2);
      expect(TopicGridLayout.of(320 - 48, TextScaler.noScaling).columns, 2);
      expect(TopicGridLayout.of(320 - 48, const TextScaler.linear(1.3)).columns, 1);
      expect(TopicGridLayout.of(360 - 48, const TextScaler.linear(1.3)).columns, 1);
      expect(TopicGridLayout.of(480 - 48, const TextScaler.linear(1.3)).columns, 2);
    });

    test('tiles are at least 56 tall and grow with the text', () {
      expect(TopicGridLayout.of(342, TextScaler.noScaling).tileHeight, 56);
      expect(TopicGridLayout.of(342, const TextScaler.linear(2)).tileHeight, 14 * 2 * 1.25 * 2 + 18);
    });
  });

  group('130% text on a 320 dp phone', () {
    Future<void> pumpTopics(WidgetTester tester, Size size) async {
      await tester.runAsync(loadFonts);
      tester.view.physicalSize = size * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final local = LocalStore(await SharedPreferences.getInstance());
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            localStoreProvider.overrideWithValue(local),
            authServiceProvider.overrideWithValue(FakeAuth()),
            repositoryProvider.overrideWithValue(FakeRepo()),
            seasonalPreviewProvider.overrideWithValue('none'),
          ],
          child: MaterialApp(theme: buildTheme(Brightness.dark), home: const TopicsScreen()),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }

    for (final size in const [Size(320, 658), Size(360, 640)]) {
      testWidgets('onboarding topics: every name whole, one column (${size.width.round()} dp)', (tester) async {
        await big(tester);
        await pumpTopics(tester, size);
        final scrollable = find.byType(Scrollable).first;
        double? left;
        for (final t in Topic.all) {
          final name = find.text(t.name);
          await tester.scrollUntilVisible(name, 120, scrollable: scrollable);
          await tester.pump();
          expectWordsWhole(tester, name);
          final x = tester.getRect(name).left;
          expect(x, left ?? x, reason: '${t.name} is not in the single column');
          left = x;
        }
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('onboarding topics: two columns at normal text on a 390 dp phone', (tester) async {
      await pumpTopics(tester, const Size(390, 844));
      Rect tile(String name) => tester.getRect(find.ancestor(of: find.text(name), matching: find.byType(InkWell)).first);
      final a = tile('Business & Startup');
      final b = tile('Tech & AI');
      expect(a.top, b.top);
      expect(b.left, greaterThan(a.right));
    });

    const titles = ['Subscription', 'Devices', 'Native language', 'English level', 'Flashcard front side', 'Subtitle size', 'Version'];

    for (final light in [false, true]) {
      testWidgets('Settings: titles whole, values under them (${light ? 'light' : 'dark'})', (tester) async {
        await big(tester);
        await pumpApp(tester, location: '/settings', light: light, prefs: {'onboarded': true, 'level': 5.0});
        tester.view.physicalSize = const Size(320 * 3, 658 * 3);
        await tester.pumpAndSettle();
        expect(settingsRowsStacked(tester.element(find.byType(SettingsScreen))), isTrue);
        final scrollable = find.byType(Scrollable).first;
        for (final title in titles) {
          final f = find.text(title);
          await tester.scrollUntilVisible(f, 120, scrollable: scrollable);
          await tester.pumpAndSettle();
          expectWordsWhole(tester, f);
        }
        // The values moved under their titles: 'Free' sits below 'Subscription'.
        await tester.scrollUntilVisible(find.text('Subscription'), -120, scrollable: scrollable);
        await tester.pumpAndSettle();
        final sub = tester.getRect(find.text('Subscription'));
        final free = tester.getRect(find.text('Free'));
        expect(free.top, greaterThanOrEqualTo(sub.bottom - 1));
        // S / M / L sit under "Subtitle size", not beside it.
        await tester.scrollUntilVisible(find.text('Subtitle size'), 120, scrollable: scrollable);
        await tester.pumpAndSettle();
        final label = tester.getRect(find.text('Subtitle size'));
        final sizes = tester.getRect(find.byType(SegmentedButton<double>));
        expect(sizes.top, greaterThanOrEqualTo(label.bottom - 1));
        expect(sizes.right, lessThanOrEqualTo(320));
        // The version number sits under "Version" (QA round 7 Android L5: "Ve / rsi / on").
        final version = find.byKey(const ValueKey('settings-version'));
        await tester.scrollUntilVisible(version, 120, scrollable: scrollable);
        await tester.pumpAndSettle();
        final vTitle = tester.getRect(find.descendant(of: version, matching: find.text('Version')));
        final vValue = tester.getRect(find.descendant(of: version, matching: find.textContaining(appVersionLabel)));
        expect(vValue.top, greaterThanOrEqualTo(vTitle.bottom - 1));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('Settings at normal text on a 390 dp phone keeps values beside the titles', (tester) async {
      await pumpApp(tester, location: '/settings', prefs: {'onboarded': true, 'level': 5.0});
      await tester.pumpAndSettle();
      expect(settingsRowsStacked(tester.element(find.byType(SettingsScreen))), isFalse);
      final sub = tester.getRect(find.text('Subscription'));
      final free = tester.getRect(find.text('Free'));
      expect(free.left, greaterThan(sub.right));
      expect((free.center.dy - sub.center.dy).abs(), lessThan(4));
      final version = find.byKey(const ValueKey('settings-version'));
      await tester.scrollUntilVisible(version, 120, scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      final vTitle = tester.getRect(find.descendant(of: version, matching: find.text('Version')));
      final vValue = tester.getRect(find.descendant(of: version, matching: find.textContaining(appVersionLabel)));
      expect(vValue.left, greaterThan(vTitle.right));
    });
  });
}
