import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/features/home/home_screen.dart';
import 'package:solo_tube/features/seasonal/seasonal_controller.dart';
import 'package:solo_tube/theme/app_theme.dart';
import 'package:solo_tube/widgets/tap_target.dart';

import '../support/fakes.dart';
import '../support/harness.dart';
import '../support/touch_area.dart';

/// QA round 4 #21: controls drawn smaller than 44 pt (iOS) / 48 dp (Android) still
/// answer touches over that size, and look the same as before.
void main() {
  testWidgets('Settings: Appearance segments (28 px to look at) and the S / M / L sizes', (t) async {
    await pumpApp(t, location: '/settings');
    expectTouchArea(t, find.byIcon(Icons.arrow_back_ios_new_rounded), find.byType(IconButton).first, wide: true, reason: 'Back');
    await t.scrollUntilVisible(find.text('System'), 200, scrollable: find.byType(Scrollable).first);
    await Scrollable.ensureVisible(t.element(find.text('System')), alignment: 0.5);
    await t.pumpAndSettle();
    for (final label in ['System', 'Light', 'Dark']) {
      final segment = find.ancestor(of: find.text(label), matching: find.byType(GestureDetector)).first;
      final drawn = find.ancestor(of: find.text(label), matching: find.byType(AnimatedContainer)).first;
      expect(t.getSize(drawn).height, 28, reason: label);
      expectTouchArea(t, drawn, segment, reason: label);
    }
    await Scrollable.ensureVisible(t.element(find.text('S')), alignment: 0.5);
    await t.pumpAndSettle();
    for (final label in ['S', 'M', 'L']) {
      expectTouchArea(t, find.text(label), find.byType(SegmentedButton<double>), reason: label);
    }
  }, variant: phones);

  testWidgets('Premium: Restore, Terms and Privacy', (t) async {
    await pumpApp(t, location: '/premium');
    await t.scrollUntilVisible(find.text('Privacy'), 200, scrollable: find.byType(Scrollable).first);
    for (final label in ['Terms', 'Privacy', 'Restore in the app']) {
      expectTouchArea(
        t,
        find.text(label),
        find.ancestor(of: find.text(label), matching: find.byType(TextButton)),
        reason: label,
      );
    }
  }, variant: phones);

  testWidgets('Home: the For You / Following / Trending pills (32 px to look at)', (t) async {
    await t.runAsync(loadFonts);
    t.view.physicalSize = const Size(390 * 3, 844 * 3);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    final local = LocalStore(await SharedPreferences.getInstance());
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          localStoreProvider.overrideWithValue(local),
          authServiceProvider.overrideWithValue(FakeAuth()),
          repositoryProvider.overrideWithValue(FakeRepo()),
          seasonalPreviewProvider.overrideWithValue('none'),
        ],
        child: MaterialApp(theme: buildTheme(Brightness.dark), home: const HomeScreen()),
      ),
    );
    await t.pump(const Duration(milliseconds: 100));
    for (final label in ['For You', 'Following', 'Trending']) {
      final pill = find.ancestor(of: find.text(label), matching: find.byType(TapTarget));
      final drawn = find.ancestor(of: find.text(label), matching: find.byType(Material)).first;
      expect(t.getSize(drawn).height, 32, reason: label);
      expect(t.getRect(drawn).top - t.getRect(find.byKey(const ValueKey('home-chips'))).top, 12, reason: '$label: drawn where it was');
      expectTouchArea(t, drawn, pill, reason: label);
    }
    await t.tapAt(t.getRect(find.ancestor(of: find.text('Trending'), matching: find.byType(Material)).first).topCenter + const Offset(0, -6));
    await t.pump();
    expect(t.widget<Text>(find.text('Trending')).style?.fontWeight, FontWeight.w700, reason: 'a touch just above the pill selects it');
  }, variant: phones);
}
