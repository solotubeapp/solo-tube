import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/widgets/snack_bars.dart';

/// QA round 5 M3: snack bars with an action (Undo, View) never went away, and
/// followed the learner to other screens.
void main() {
  SnackBarAction undo() => SnackBarAction(label: 'Undo', onPressed: () {});

  testWidgets('actionSnackBar goes away by itself: 4 s, 10 s with a screen reader', (t) async {
    late SnackBar plain, accessible;
    await t.pumpWidget(
      MaterialApp(
        home: Column(
          children: [
            Builder(
              builder: (c) => Text('${(plain = actionSnackBar(c, content: const Text('x'), action: undo())).duration}'),
            ),
            MediaQuery(
              data: const MediaQueryData(accessibleNavigation: true),
              child: Builder(
                builder: (c) => Text('${(accessible = actionSnackBar(c, content: const Text('x'), action: undo())).duration}'),
              ),
            ),
          ],
        ),
      ),
    );
    expect(plain.persist, isFalse);
    expect(plain.duration, actionSnackBarDuration);
    expect(accessible.persist, isFalse);
    expect(accessible.duration, accessibleActionSnackBarDuration);
  });

  Future<GoRouter> pumpRouter(WidgetTester t, PageSnackBars snacks) async {
    Widget page(String name) => Scaffold(
      body: Builder(
        builder: (c) => Column(
          children: [
            Text('page:$name'),
            TextButton(
              onPressed: () => snacks.show(ScaffoldMessenger.of(c), actionSnackBar(c, content: Text('Removed on $name'), action: undo())),
              child: const Text('remove'),
            ),
            TextButton(
              onPressed: () => ScaffoldMessenger.of(c).showSnackBar(const SnackBar(content: Text('Done'))),
              child: const Text('plain'),
            ),
          ],
        ),
      ),
    );
    final router = GoRouter(
      initialLocation: '/words',
      routes: [
        GoRoute(path: '/words', builder: (_, _) => page('words')),
        GoRoute(path: '/home', builder: (_, _) => page('home')),
      ],
    );
    addTearDown(router.dispose);
    final perPage = SnackBarsPerPage(changes: router.routerDelegate, path: () => router.routerDelegate.currentConfiguration.uri.path, snackBars: snacks);
    addTearDown(perPage.dispose);
    await t.pumpWidget(MaterialApp.router(routerConfig: router));
    return router;
  }

  testWidgets('an Undo message times out after 4 s', (t) async {
    final snacks = PageSnackBars.instance;
    await pumpRouter(t, snacks);
    await t.tap(find.text('remove'));
    await t.pumpAndSettle();
    expect(find.text('Removed on words'), findsOneWidget);
    expect(snacks.isShowing, isTrue);
    await t.pump(const Duration(seconds: 3));
    expect(find.text('Removed on words'), findsOneWidget);
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    expect(find.text('Removed on words'), findsNothing);
    expect(snacks.isShowing, isFalse);
  });

  testWidgets('an Undo message closes on another page, not on a new query', (t) async {
    final snacks = PageSnackBars.instance;
    final router = await pumpRouter(t, snacks);
    await t.tap(find.text('remove'));
    await t.pumpAndSettle();
    router.go('/words?filter=review');
    await t.pumpAndSettle();
    expect(find.text('Removed on words'), findsOneWidget, reason: 'same page');
    router.go('/home');
    await t.pumpAndSettle();
    expect(find.text('page:home'), findsOneWidget);
    expect(find.text('Removed on words'), findsNothing);
    expect(snacks.isShowing, isFalse);
  });

  testWidgets('a second message replaces the first; a page change clears both', (t) async {
    final snacks = PageSnackBars.instance;
    final router = await pumpRouter(t, snacks);
    await t.tap(find.text('remove'));
    await t.pump();
    await t.tap(find.text('remove'));
    await t.pump(); // the first is still on its way out, the second waits
    router.go('/home');
    await t.pumpAndSettle();
    expect(find.textContaining('Removed on'), findsNothing);
    expect(snacks.isShowing, isFalse);
  });

  testWidgets('a plain message reporting what was done may outlive its page', (t) async {
    final router = await pumpRouter(t, PageSnackBars.instance);
    await t.tap(find.text('plain'));
    await t.pumpAndSettle();
    router.go('/home');
    await t.pumpAndSettle();
    expect(find.text('Done'), findsOneWidget);
  });
}
