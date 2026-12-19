import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/core/site_links.dart';
import 'package:solo_tube/features/premium/premium_screen.dart';
import 'package:solo_tube/theme/app_theme.dart';

/// QA round 6 iPad L2: the web's "Get Premium in the app" sheet had only OK.
void main() {
  Future<List<Uri>> pump(WidgetTester tester, {String appStore = '', String playStore = '', TargetPlatform? platform}) async {
    final opened = <Uri>[];
    final before = externalUrlOpener;
    externalUrlOpener = (uri) async {
      opened.add(uri);
      return true;
    };
    addTearDown(() => externalUrlOpener = before);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(24),
            child: StoreButtons(appStore: appStore, playStore: playStore, platform: platform),
          ),
        ),
      ),
    );
    return opened;
  }

  OutlinedButton button(WidgetTester tester, String name) => tester.widget<OutlinedButton>(find.byKey(ValueKey('store-$name')));

  testWidgets('no store URL yet: both disabled, "Coming soon"', (tester) async {
    final handle = tester.ensureSemantics();
    await pump(tester);
    expect(button(tester, 'App Store').onPressed, isNull);
    expect(button(tester, 'Google Play').onPressed, isNull);
    expect(find.text('Coming soon'), findsNWidgets(2));
    expect(find.bySemanticsLabel('App Store, coming soon'), findsOneWidget);
    expect(find.bySemanticsLabel('Google Play, coming soon'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('a published store opens its page; the other stays "Coming soon"', (tester) async {
    final handle = tester.ensureSemantics();
    final opened = await pump(tester, appStore: 'https://apps.apple.com/app/id123');
    expect(find.text('Coming soon'), findsOneWidget);
    expect(find.bySemanticsLabel('Open App Store'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('store-App Store')));
    await tester.tap(find.byKey(const ValueKey('store-Google Play')));
    expect(opened, [Uri.parse('https://apps.apple.com/app/id123')]);
    handle.dispose();
  });

  testWidgets('both published: each opens its own page; a failing opener is harmless', (tester) async {
    final opened = await pump(tester, appStore: 'https://apps.apple.com/app/id123', playStore: 'https://play.google.com/store/apps/details?id=x');
    await tester.tap(find.byKey(const ValueKey('store-Google Play')));
    expect(opened.single.host, 'play.google.com');
    externalUrlOpener = (_) => throw StateError('no browser');
    await tester.tap(find.byKey(const ValueKey('store-App Store')));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  for (final (platform, first) in const [
    (TargetPlatform.iOS, 'App Store'),
    (TargetPlatform.macOS, 'App Store'), // an iPad's Safari reports a Mac
    (TargetPlatform.android, 'Google Play'),
    (TargetPlatform.windows, 'Google Play'),
  ]) {
    testWidgets('${platform.name}: $first first, both at least 48 tall', (tester) async {
      await pump(tester, platform: platform);
      final a = tester.getRect(find.byKey(const ValueKey('store-App Store')));
      final g = tester.getRect(find.byKey(const ValueKey('store-Google Play')));
      expect(first == 'App Store' ? a.left < g.left : g.left < a.left, isTrue);
      expect(a.height, greaterThanOrEqualTo(48));
      expect(g.height, greaterThanOrEqualTo(48));
    });
  }

  testWidgets('openExternal never throws', (tester) async {
    final before = externalUrlOpener;
    addTearDown(() => externalUrlOpener = before);
    externalUrlOpener = (_) async => throw Exception('x');
    await openExternal(Uri.parse('https://example.com'));
  });
}
