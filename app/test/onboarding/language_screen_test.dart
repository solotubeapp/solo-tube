import 'package:flutter/rendering.dart' show SemanticsNode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/features/onboarding/language_screen.dart';
import 'package:solo_tube/theme/app_theme.dart';

import '../support/fakes.dart';
import '../support/harness.dart' show loadFonts;

void main() {
  Future<LocalStore> pump(WidgetTester t, {Map<String, Object> prefs = const {}, Size size = const Size(390, 844)}) async {
    await t.runAsync(loadFonts);
    t.view.physicalSize = size * 3;
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues(prefs);
    final local = LocalStore(await SharedPreferences.getInstance());
    final router = GoRouter(
      initialLocation: '/onboarding/language',
      routes: [
        GoRoute(path: '/onboarding/language', builder: (_, _) => const LanguageScreen()),
        GoRoute(path: '/onboarding/level', builder: (_, _) => const Scaffold(body: Text('route:level'))),
      ],
    );
    addTearDown(router.dispose);
    await t.pumpWidget(
      ProviderScope(
        overrides: [localStoreProvider.overrideWithValue(local), authServiceProvider.overrideWithValue(FakeAuth()), repositoryProvider.overrideWithValue(FakeRepo())],
        child: MaterialApp.router(theme: buildTheme(Brightness.dark), routerConfig: router),
      ),
    );
    await t.pumpAndSettle();
    return local;
  }

  SemanticsNode node(WidgetTester t, String name) => t.getSemantics(find.ancestor(of: find.text(name), matching: find.byType(Semantics)).first);

  testWidgets('Vietnamese is offered and selected; the rest are marked coming soon', (t) async {
    final handle = t.ensureSemantics();
    await pump(t);
    expect(find.text('Coming soon'), findsNWidgets(5));
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    expect(node(t, 'Vietnamese'), containsSemantics(isSelected: true, isEnabled: true, isButton: true));
    expect(node(t, 'Japanese'), containsSemantics(hasEnabledState: true, isEnabled: false, isSelected: false));
    handle.dispose();
  });

  testWidgets('a coming-soon language cannot be picked', (t) async {
    final local = await pump(t);
    await t.tap(find.text('Japanese'));
    await t.pumpAndSettle();
    expect(local.nativeLang, 'vi');
  });

  testWidgets('a stored language not offered yet shows nothing selected; tapping Vietnamese picks it', (t) async {
    final local = await pump(t, prefs: {'native_lang': 'ja'});
    expect(find.byIcon(Icons.check_rounded), findsNothing);
    await t.tap(find.text('Vietnamese'));
    await t.pumpAndSettle();
    expect(local.nativeLang, 'vi');
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
  });

  testWidgets('Continue goes to the level step; nothing overflows on a small phone', (t) async {
    await pump(t, size: const Size(320, 568));
    expect(t.takeException(), isNull);
    await t.tap(find.text('Continue'));
    await t.pumpAndSettle();
    expect(find.text('route:level'), findsOneWidget);
  });
}
