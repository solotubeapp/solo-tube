import 'package:flutter/rendering.dart' show SemanticsNode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/features/onboarding/language_screen.dart';
import 'package:solo_tube/l10n/native_language.dart';
import 'package:solo_tube/theme/app_theme.dart';

import '../support/fakes.dart';
import '../support/harness.dart' show loadFonts;

class _Env {
  _Env(this.local, this.router, this.container);
  final LocalStore local;
  final GoRouter router;
  final ProviderContainer container;
  String get location => router.routerDelegate.currentConfiguration.uri.toString();
}

void main() {
  const english = [Locale('en', 'US')];
  const vietnamese = [Locale('vi', 'VN'), Locale('en', 'US')];

  Future<_Env> pump(
    WidgetTester t, {
    Map<String, Object> prefs = const {},
    Size size = const Size(390, 844),
    List<Locale> locales = english,
    AuthState auth = const AuthState(AuthKind.guest, uid: 'guest-1'),
    bool fromWelcome = false,
  }) async {
    await t.runAsync(loadFonts);
    t.view.physicalSize = size * 3;
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues(prefs);
    final local = LocalStore(await SharedPreferences.getInstance());
    final router = GoRouter(
      initialLocation: fromWelcome ? '/welcome' : '/onboarding/language',
      routes: [
        GoRoute(
          path: '/onboarding/language',
          builder: (_, _) => LanguageScreen(deviceLocales: locales),
        ),
        GoRoute(
          path: '/onboarding/level',
          builder: (_, _) => const Scaffold(body: Text('route:level')),
        ),
        GoRoute(
          path: '/welcome',
          builder: (_, _) => const Scaffold(body: Text('route:welcome')),
        ),
      ],
    );
    addTearDown(router.dispose);
    final container = ProviderContainer(
      overrides: [
        localStoreProvider.overrideWithValue(local),
        authServiceProvider.overrideWithValue(FakeAuth(state: auth)),
        repositoryProvider.overrideWithValue(FakeRepo()),
      ],
    );
    addTearDown(container.dispose);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(theme: buildTheme(Brightness.dark), routerConfig: router),
      ),
    );
    if (fromWelcome) {
      router.push('/onboarding/language');
    }
    await t.pumpAndSettle();
    return _Env(local, router, container);
  }

  SemanticsNode node(WidgetTester t, String name) => t.getSemantics(find.ancestor(of: find.text(name), matching: find.byType(Semantics)).first);
  FilledButton continueButton(WidgetTester t) =>
      t.widget<FilledButton>(find.descendant(of: find.byKey(const ValueKey('language-continue')), matching: find.byType(FilledButton)));

  group('before a language is picked (a device in a language not offered)', () {
    testWidgets('every language reads in its own name and in English; nothing is selected; Continue waits', (t) async {
      final handle = t.ensureSemantics();
      await pump(t);
      for (final l in NativeLanguage.all) {
        expect(find.text(l.localName), findsOneWidget, reason: l.code);
        expect(find.text(l.englishName), findsOneWidget, reason: l.code);
      }
      expect(find.text("What's your native language?"), findsOneWidget);
      expect(find.byKey(const ValueKey('language-title-en')), findsNothing, reason: 'the header is English alone');
      expect(find.text('Coming soon'), findsNWidgets(5));
      expect(find.byIcon(Icons.check_rounded), findsNothing);
      expect(find.text('Choose your language'), findsOneWidget);
      expect(continueButton(t).onPressed, isNull);
      expect(node(t, 'Vietnamese'), isSemantics(isSelected: false, isEnabled: true, isButton: true));
      expect(node(t, 'Japanese'), isSemantics(hasEnabledState: true, isEnabled: false, isSelected: false));
      handle.dispose();
    });

    testWidgets('picking Vietnamese turns the screen Vietnamese, with the English question kept under it', (t) async {
      final handle = t.ensureSemantics();
      final env = await pump(t);
      await t.tap(find.text('Tiếng Việt'));
      await t.pumpAndSettle();
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
      expect(node(t, 'Vietnamese'), isSemantics(isSelected: true, isEnabled: true, isButton: true));
      expect(find.text('Tiếng mẹ đẻ của bạn là gì?'), findsOneWidget);
      expect(find.text("What's your native language?"), findsOneWidget);
      expect(find.text('Sắp ra mắt'), findsNWidgets(5));
      expect(find.text('Tiếp tục'), findsOneWidget);
      expect(env.local.nativeLangChosen, isFalse, reason: 'chosen only on Continue');
      handle.dispose();
    });

    testWidgets('a coming-soon language cannot be picked', (t) async {
      final env = await pump(t);
      await t.tap(find.text('Japanese'));
      await t.pumpAndSettle();
      expect(find.byIcon(Icons.check_rounded), findsNothing);
      expect(continueButton(t).onPressed, isNull);
      expect(env.local.nativeLangChosen, isFalse);
    });
  });

  testWidgets('a Vietnamese device starts with Vietnamese selected and the screen in Vietnamese', (t) async {
    await pump(t, locales: vietnamese);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    expect(find.text('Tiếng mẹ đẻ của bạn là gì?'), findsOneWidget);
    expect(continueButton(t).onPressed, isNotNull);
  });

  testWidgets('a stored language not offered yet shows nothing selected', (t) async {
    await pump(t, prefs: {'native_lang': 'ja', 'native_lang_chosen': true}, locales: vietnamese);
    expect(find.byIcon(Icons.check_rounded), findsNothing, reason: 'the chosen language wins over the device');
  });

  group('Continue', () {
    testWidgets('keeps the language and opens Welcome', (t) async {
      final env = await pump(t);
      await t.tap(find.text('Tiếng Việt'));
      await t.pumpAndSettle();
      await t.tap(find.text('Tiếp tục'));
      await t.pumpAndSettle();
      expect(find.text('route:welcome'), findsOneWidget);
      expect(env.local.nativeLang, 'vi');
      expect(env.local.nativeLangChosen, isTrue);
      expect(env.container.read(profileProvider).nativeLangChosen, isTrue);
    });

    testWidgets('signed in to an account that has not finished onboarding: the level step', (t) async {
      await pump(
        t,
        locales: vietnamese,
        auth: const AuthState(AuthKind.account, uid: 'u1'),
      );
      await t.tap(find.text('Tiếp tục'));
      await t.pumpAndSettle();
      expect(find.text('route:level'), findsOneWidget);
    });

    testWidgets('opened from Welcome: a back button, and Continue returns there', (t) async {
      final env = await pump(t, prefs: {'native_lang': 'vi', 'native_lang_chosen': true}, fromWelcome: true);
      expect(find.byIcon(Icons.check_rounded), findsOneWidget, reason: 'the language already chosen');
      expect(find.byTooltip('Quay lại'), findsOneWidget);
      await t.tap(find.text('Tiếp tục'));
      await t.pumpAndSettle();
      expect(env.location, '/welcome');
      env.router.push('/onboarding/language');
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Quay lại'));
      await t.pumpAndSettle();
      expect(env.location, '/welcome');
    });

    testWidgets('the first screen has no back button', (t) async {
      await pump(t, locales: vietnamese);
      expect(find.byTooltip('Quay lại'), findsNothing);
      expect(find.byTooltip('Back'), findsNothing);
    });
  });

  for (final scale in [1.0, 1.3]) {
    testWidgets('320x568 at ${(scale * 100).round()}%, in Vietnamese: nothing overflows; every language and Continue can be reached', (t) async {
      t.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await pump(t, size: const Size(320, 568), locales: vietnamese);
      expect(t.takeException(), isNull);
      await t.scrollUntilVisible(find.text('中文'), 100);
      expect(t.takeException(), isNull);
      final button = t.getRect(find.byKey(const ValueKey('language-continue')));
      expect(button.bottom, lessThanOrEqualTo(568));
      await t.tap(find.text('Tiếp tục'));
      await t.pumpAndSettle();
      expect(find.text('route:welcome'), findsOneWidget);
    });
  }

  group('NativeLanguage', () {
    test('the device language, when offered: the first offered one in order of preference', () {
      expect(NativeLanguage.fromLocales(const [Locale('vi')]), 'vi');
      expect(NativeLanguage.fromLocales(const [Locale('th'), Locale('vi', 'VN')]), 'vi', reason: 'Thai is coming soon');
      expect(NativeLanguage.fromLocales(const [Locale('en', 'US'), Locale('ja')]), isNull);
      expect(NativeLanguage.fromLocales(const []), isNull);
    });

    test('codes', () {
      expect(NativeLanguage.byCode('vi')!.localName, 'Tiếng Việt');
      expect(NativeLanguage.byCode('xx'), isNull);
      expect(NativeLanguage.isAvailable('vi'), isTrue);
      expect(NativeLanguage.isAvailable('ja'), isFalse);
      expect(NativeLanguage.isAvailable(null), isFalse);
    });
  });
}
