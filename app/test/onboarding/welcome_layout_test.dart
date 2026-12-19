import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/features/onboarding/welcome_screen.dart';
import 'package:solo_tube/l10n/onboarding_strings.dart';
import 'package:solo_tube/theme/app_theme.dart';

import '../support/fakes.dart';
import '../support/harness.dart' show loadFonts;

/// QA round 4 #8: on short phones the story ran under the buttons with no sign that
/// it scrolls, and the demo word card's meaning ran off the card on iPhone SE.
/// QA round 5, iPhone L6: at 320x568 the word card covered the demo subtitle.
///
/// Welcome speaks the native language picked first (Vietnamese runs longer than
/// English), so every check runs in both.
void main() {
  Future<GoRouter> pump(WidgetTester t, Size size, OnboardingStrings s) async {
    await t.runAsync(loadFonts);
    t.view.physicalSize = size * 3;
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues(s.code == 'vi' ? {'native_lang': 'vi', 'native_lang_chosen': true} : {});
    final local = LocalStore(await SharedPreferences.getInstance());
    final router = GoRouter(
      initialLocation: '/welcome',
      routes: [
        GoRoute(path: '/welcome', builder: (_, _) => const WelcomeScreen()),
        GoRoute(
          path: '/onboarding/language',
          builder: (_, _) => const Scaffold(body: Text('route:language')),
        ),
        GoRoute(
          path: '/onboarding/level',
          builder: (_, _) => const Scaffold(body: Text('route:level')),
        ),
        GoRoute(
          path: '/signin',
          builder: (_, _) => const Scaffold(body: Text('route:signin')),
        ),
      ],
    );
    addTearDown(router.dispose);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          localStoreProvider.overrideWithValue(local),
          authServiceProvider.overrideWithValue(FakeAuth()),
          repositoryProvider.overrideWithValue(FakeRepo()),
        ],
        child: MaterialApp.router(theme: buildTheme(Brightness.dark), routerConfig: router),
      ),
    );
    await t.pumpAndSettle();
    return router;
  }

  for (final strings in const <OnboardingStrings>[EnOnboardingStrings(), ViOnboardingStrings()]) {
    group(strings.code, () {
      final s = strings;
      double fade(WidgetTester t) => t.widget<AnimatedOpacity>(find.byKey(const ValueKey('more-below-fade'))).opacity;

      for (final size in const [Size(320, 568), Size(393, 659), Size(390, 844)]) {
        testWidgets('${s.code}: ${size.width.toInt()}x${size.height.toInt()}: nothing overflows, the word card stays inside the player', (t) async {
          await pump(t, size, s);
          expect(t.takeException(), isNull);
          final meaning = t.getRect(find.text(s.demoMeaning));
          expect(meaning.right, lessThanOrEqualTo(size.width - 24), reason: 'inside the demo player');
          // QA round 5, iPhone L6: the popup hid most of the demo subtitle at 320x568.
          final popup = t.getRect(find.byKey(const ValueKey('demo-word-popup')));
          final subtitle = t.getRect(find.textContaining('costs more than my lunch'));
          expect(popup.bottom, lessThanOrEqualTo(subtitle.top), reason: 'the word popup leaves the subtitle readable');
          expect(popup.top, greaterThanOrEqualTo(t.getRect(find.text(s.demoBadge)).bottom), reason: 'and the level badge');
          final buttons = t.getRect(find.text(s.getStarted)).top;
          final body = find.text(s.welcomeBody);
          final cut = t.getRect(body).bottom > buttons - 4;
          expect(fade(t), cut ? 1 : 0, reason: 'text under the fold fades out (and only then)');
          if (cut) {
            await t.drag(find.byType(SingleChildScrollView), const Offset(0, -400));
            await t.pumpAndSettle();
            expect(fade(t), 0, reason: 'scrolled to the end');
          }
        });
      }

      testWidgets('${s.code}: iPhone 15 in Safari: the whole story fits above the buttons', (t) async {
        await pump(t, const Size(393, 659), s);
        expect(t.getRect(find.text(s.welcomeBody)).bottom, lessThanOrEqualTo(t.getRect(find.text(s.getStarted)).top));
      });

      for (final size in const [Size(320, 568), Size(320, 658), Size(360, 640)]) {
        testWidgets('${s.code}: ${size.width.toInt()}x${size.height.toInt()} at 130%: the word card clears the badge and the subtitle (QA round 8 Android)', (
          t,
        ) async {
          t.platformDispatcher.textScaleFactorTestValue = 1.3;
          addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
          await pump(t, size, s);
          expect(t.takeException(), isNull);
          final popup = t.getRect(find.byKey(const ValueKey('demo-word-popup')));
          final save = t.getRect(find.text(s.demoSave));
          final subtitle = t.getRect(find.textContaining('costs more than my lunch'));
          expect(save.bottom, lessThanOrEqualTo(subtitle.top), reason: '"+ Save word" clear of the sentence');
          expect(popup.bottom, lessThanOrEqualTo(subtitle.top));
          expect(popup.top, greaterThanOrEqualTo(t.getRect(find.text(s.demoBadge)).bottom));
        });
      }
    });
  }
}
