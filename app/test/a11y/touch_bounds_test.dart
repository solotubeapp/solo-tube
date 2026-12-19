import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/features/auth/sign_in_screen.dart';
import 'package:solo_tube/features/onboarding/welcome_screen.dart';
import 'package:solo_tube/models/discover_models.dart';
import 'package:solo_tube/theme/app_theme.dart';
import 'package:solo_tube/widgets/common.dart';

import '../discover/screens_test.dart' show ScreensRepo, cityId, pump;
import '../support/fakes.dart';
import '../support/harness.dart';
import '../support/small_targets.dart';
import '../support/touch_area.dart';

/// QA round 5 (iPhone #21, Android M5, iPad L1): what a screen reader frames, and
/// what QA measures, is at least 44 pt (iOS) / 48 dp (Android) for every control,
/// however small it is drawn: back arrows, chips, Restore / Terms / Privacy, the
/// Subtitle size segments, the level choices, Sign in, Copy, the mute bell.
void main() {
  for (final location in ['/settings', '/words', '/profile', '/premium', '/invite', '/saved', '/history', '/streak']) {
    testWidgets(location, (t) async {
      final semantics = t.ensureSemantics();
      await pumpApp(t, location: location, words: [word('first'), word('history')]);
      expect(smallTargets(t), isEmpty);
      // The rest of the page, scrolled into view.
      final scrollable = find.byType(Scrollable);
      if (scrollable.evaluate().isNotEmpty) {
        await t.drag(scrollable.first, const Offset(0, -2000), warnIfMissed: false);
        await t.pumpAndSettle();
        expect(smallTargets(t), isEmpty, reason: 'scrolled down');
      }
      semantics.dispose();
    }, variant: phones);
  }

  testWidgets('Settings: the level choices are full-size radio buttons', (t) async {
    final semantics = t.ensureSemantics();
    await pumpApp(t, location: '/settings', prefs: {'level': 5.0});
    await t.tap(find.text('English level'));
    await t.pumpAndSettle();
    expect(smallTargets(t), isEmpty);
    final chosen = t.getSemantics(find.ancestor(of: find.text('5 · B1'), matching: find.byType(ChoiceSemantics))).getSemanticsData();
    expect(chosen.flagsCollection.isInMutuallyExclusiveGroup, isTrue, reason: 'a radio button, not a checkbox');
    expect(chosen.hasAction(SemanticsAction.tap), isTrue);
    semantics.dispose();
  }, variant: phones);

  for (final location in ['/search', '/following', '/channel/$cityId', '/notifications']) {
    testWidgets(location, (t) async {
      final semantics = t.ensureSemantics();
      final repo = ScreensRepo()
        ..followed = [const ChannelSummary(id: cityId, title: 'City Diaries', thumbnailUrl: '', videoCount: 3, levelMin: 4, levelMax: 6, following: true)];
      await pump(t, location, repo);
      // The search field fills its 44 px pill.
      expect(smallTargets(t, ignore: {'Search videos, channels or words'}), isEmpty);
      expect(smallTargets(t, min: 44), isEmpty);
      semantics.dispose();
    }, variant: phones);
  }

  for (final (name, screen) in [('sign-in', const SignInScreen()), ('welcome', const WelcomeScreen())]) {
    testWidgets('$name: Continue as guest, I already have an account', (t) async {
      final semantics = t.ensureSemantics();
      await t.runAsync(loadFonts);
      t.view.physicalSize = const Size(375 * 3, 667 * 3);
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
          ],
          child: MaterialApp(theme: buildTheme(Brightness.dark), home: screen),
        ),
      );
      await t.pump(const Duration(seconds: 1));
      // Terms and Privacy Policy are links inside a sentence.
      expect(smallTargets(t, ignore: {'Terms', 'Privacy Policy'}), isEmpty);
      semantics.dispose();
    }, variant: phones);
  }
}
