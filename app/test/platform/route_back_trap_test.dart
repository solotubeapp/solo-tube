import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/core/platform/back_trap.dart';
import 'package:solo_tube/core/platform/browser_history.dart';
import 'package:solo_tube/core/platform/route_back_trap.dart';
import 'package:solo_tube/widgets/nav.dart';
import 'package:solo_tube/widgets/sheets.dart';

/// A browser history: a stack of entries and one popstate listener.
class FakeHistory implements BrowserHistory {
  int entries = 1;
  int index = 0;
  bool Function()? listener;
  final routerSaw = <int>[]; // Backs the router received
  int backs = 0;
  bool asyncBack = false;
  int _pending = 0;

  @override
  String location = '/home';

  @override
  void pushDuplicate() {
    entries = index + 2;
    index++;
  }

  @override
  void back() {
    backs++;
    asyncBack ? _pending++ : pressBack();
  }

  void land() {
    for (; _pending > 0; _pending--) {
      pressBack();
    }
  }

  void pressBack() {
    if (index == 0) return;
    index--;
    final handled = listener?.call() ?? false;
    if (!handled) routerSaw.add(index);
  }

  @override
  void listen(bool Function() onPop) => listener = onPop;

  @override
  void unlisten() => listener = null;
}

void main() {
  group('stacked traps', () {
    test('Back closes the newest first: the sheet, then fullscreen', () {
      final h = FakeHistory();
      final events = <String>[];
      final fullscreen = BackTrap(h)..arm(() => events.add('fullscreen'));
      final sheet = BackTrap(h)..arm(() => events.add('sheet'));
      expect(h.index, 2);
      h.pressBack();
      expect(events, ['sheet']);
      h.pressBack();
      expect(events, ['sheet', 'fullscreen']);
      expect(h.routerSaw, isEmpty);
      h.pressBack();
      expect(h.routerSaw, isEmpty, reason: 'first entry: nothing behind');
      fullscreen.dispose();
      sheet.dispose();
    });

    test('a release on its way is swallowed by its own trap, not taken as Back by another', () {
      final h = FakeHistory()..asyncBack = true;
      final events = <String>[];
      final fullscreen = BackTrap(h)..arm(() => events.add('fullscreen'));
      final sheet = BackTrap(h)..arm(() => events.add('sheet'));
      sheet.close();
      h.land();
      expect(events, isEmpty);
      expect(fullscreen.armed, isTrue);
      expect(h.index, 1);
      h.pressBack();
      expect(events, ['fullscreen']);
      fullscreen.dispose();
    });

    test('close keeps listening until its Back lands, then lets go', () {
      final h = FakeHistory()
        ..entries = 2
        ..index = 1;
      final trap = BackTrap(h)..arm(() {});
      h.asyncBack = true;
      trap.close();
      expect(h.listener, isNotNull, reason: 'the Back from close has not landed yet');
      h.land();
      expect(h.routerSaw, isEmpty, reason: 'our own Back is hidden from the router');
      expect(h.listener, isNull);
      h.pressBack();
      expect(h.routerSaw, [0]);
    });

    test('arming an armed trap only swaps its callback (no second entry)', () {
      final h = FakeHistory();
      final events = <String>[];
      final trap = BackTrap(h)..arm(() => events.add('first'));
      trap.arm(() => events.add('second'));
      expect(h.index, 1);
      h.pressBack();
      expect(events, ['second']);
      trap.dispose();
    });

    test('close with onlyIf false keeps the entry (the app moved on)', () {
      final h = FakeHistory();
      final trap = BackTrap(h)..arm(() {});
      trap.close(onlyIf: () => false);
      expect(h.backs, 0);
      expect(h.index, 1);
      expect(h.listener, isNull);
    });
  });

  group('a Back on a stale entry (QA round 6 Android N2)', () {
    test('passThrough: the trap goes back once more and lets the router have it', () {
      final h = FakeHistory()..index = 1; // a page under this one
      late BackTrap trap;
      trap = BackTrap(h)..arm(() => trap.passThrough());
      expect(h.index, 2);
      h.pressBack(); // lands on the stale entry
      expect(h.backs, 1, reason: 'one more Back for the page underneath');
      expect(h.index, 0);
      expect(h.routerSaw, [0]);
      expect(trap.armed, isFalse);
      expect(h.listener, isNull, reason: 'the trap stopped listening');
    });

    test('without passThrough the Back is taken by the trap', () {
      final h = FakeHistory();
      final trap = BackTrap(h)..arm(() {});
      h.pressBack();
      expect(h.backs, 0);
      expect(h.routerSaw, isEmpty);
      trap.dispose();
    });
  });

  group('sheets and Back on the web', () {
    late FakeHistory h;
    late GoRouter router;

    setUp(() {
      h = FakeHistory();
      router = GoRouter(
        initialLocation: '/home',
        observers: [PagelessRouteBackTrap(history: h)],
        routes: [
          GoRoute(
            path: '/home',
            builder: (context, _) => Scaffold(
              body: Column(
                children: [
                  TextButton(
                    onPressed: () => showAppSheet<void>(
                      context: context,
                      builder: (c) => SheetSurface(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text('the sheet'),
                            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close')),
                            // Closes the sheet and leaves the page at once (popOrGo).
                            TextButton(
                              onPressed: () {
                                Navigator.pop(c);
                                h.back();
                              },
                              child: const Text('Leave'),
                            ),
                            TextButton(
                              onPressed: () {
                                Navigator.pop(c);
                                h.location = '/other'; // the router's pushState
                                context.push('/other');
                              },
                              child: const Text('Go'),
                            ),
                            // Replaces the sheet with a full-screen overlay.
                            TextButton(
                              onPressed: () => Navigator.of(c).pushReplacement(
                                MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('the overlay'))),
                              ),
                              child: const Text('Swap'),
                            ),
                            // A page over the open sheet.
                            TextButton(onPressed: () => context.push('/other'), child: const Text('Page')),
                            // A sheet inside that must not close now.
                            TextButton(
                              onPressed: () => showAppSheet<void>(
                                context: c,
                                builder: (_) => const PopScope(canPop: false, child: SheetSurface(child: Text('busy sheet'))),
                              ),
                              child: const Text('Busy'),
                            ),
                          ],
                        ),
                      ),
                    ),
                    child: const Text('Open'),
                  ),
                ],
              ),
            ),
          ),
          GoRoute(
            path: '/other',
            builder: (_, _) => const Scaffold(body: Text('route:other')),
          ),
        ],
      );
    });

    Future<void> open(WidgetTester tester) async {
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('the sheet'), findsOneWidget);
    }

    testWidgets('the browser Back closes the open sheet, the page stays', (tester) async {
      await open(tester);
      expect(h.index, 1, reason: 'the sheet added a history entry');
      h.pressBack();
      await tester.pumpAndSettle();
      expect(find.text('the sheet'), findsNothing);
      expect(h.routerSaw, isEmpty, reason: 'the router never saw that Back');
      expect(router.routerDelegate.currentConfiguration.uri.path, '/home');
    });

    testWidgets('closing the sheet in the app drops its entry again', (tester) async {
      await open(tester);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(find.text('the sheet'), findsNothing);
      expect(h.index, 0);
      expect(h.routerSaw, isEmpty);
    });

    testWidgets('closing the sheet and going back at once reaches the router (QA round 6 Android N2)', (tester) async {
      h.index = 1; // a page under /home to go back to
      await open(tester);
      await tester.tap(find.text('Leave'));
      await tester.pumpAndSettle();
      expect(find.text('the sheet'), findsNothing);
      expect(h.routerSaw, isNotEmpty, reason: 'the Back went through the sheet\'s stale entry to the router');
      expect(h.listener, isNull, reason: 'no trap is left listening');
    });

    testWidgets('a sheet replaced by an overlay hands its entry over: Back closes the overlay', (tester) async {
      await open(tester);
      await tester.tap(find.text('Swap'));
      await tester.pumpAndSettle();
      expect(find.text('the overlay'), findsOneWidget);
      expect(h.index, 1, reason: "the sheet's entry dropped, the overlay's added");
      h.pressBack();
      await tester.pumpAndSettle();
      expect(find.text('the overlay'), findsNothing);
      expect(h.routerSaw, isEmpty);
    });

    testWidgets('a sheet that refuses to close keeps its place for the next Back', (tester) async {
      await open(tester);
      await tester.tap(find.text('Busy'));
      await tester.pumpAndSettle();
      expect(find.text('busy sheet'), findsOneWidget);
      expect(h.index, 2);
      h.pressBack();
      await tester.pumpAndSettle();
      expect(find.text('busy sheet'), findsOneWidget);
      expect(h.index, 2, reason: 'armed again: a new entry for the next Back (it was not: the next Back changed the page under the sheet)');
      expect(h.routerSaw, isEmpty);
      h.pressBack();
      await tester.pumpAndSettle();
      expect(find.text('busy sheet'), findsOneWidget);
      expect(h.routerSaw, isEmpty);
    });

    testWidgets('a Back for a sheet under another page takes the sheet away, not the page', (tester) async {
      await open(tester);
      await tester.tap(find.text('Page'));
      await tester.pumpAndSettle();
      expect(find.text('route:other'), findsOneWidget);
      h.pressBack();
      await tester.pumpAndSettle();
      expect(find.text('route:other'), findsOneWidget);
      expect(h.routerSaw, isEmpty);
      router.pop();
      await tester.pumpAndSettle();
      expect(find.text('the sheet'), findsNothing, reason: 'the sheet was removed under the page');
    });

    testWidgets('closing the sheet to go to another page keeps that navigation', (tester) async {
      await open(tester);
      await tester.tap(find.text('Go'));
      await tester.pumpAndSettle();
      expect(find.text('route:other'), findsOneWidget);
      expect(h.backs, 0, reason: 'going back now would undo the navigation');
    });
  });

  group('popOrGo on the web', () {
    testWidgets('pops with the browser Back (no new history entry), else replaces with the fallback', (tester) async {
      final h = FakeHistory();
      final router = GoRouter(
        initialLocation: '/watch',
        routes: [
          GoRoute(
            path: '/home',
            builder: (_, _) => const Scaffold(body: Text('route:home')),
          ),
          GoRoute(
            path: '/watch',
            builder: (context, _) => Scaffold(
              body: Column(
                children: [
                  TextButton(
                    onPressed: () => popOrGo(context, '/home', history: h),
                    child: const Text('Back'),
                  ),
                  TextButton(onPressed: () => context.push('/watch'), child: const Text('Again')),
                ],
              ),
            ),
          ),
        ],
      );
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.tap(find.text('Again'));
      await tester.pumpAndSettle();
      h
        ..entries = 2
        ..index = 1;
      await tester.tap(find.text('Back').last);
      await tester.pumpAndSettle();
      expect(h.backs, 1, reason: 'the in-app Back is the browser Back');
      expect(h.routerSaw, [0]);

      // The first page (a deep link): nothing to pop, go to the fallback.
      final first = GoRouter(
        initialLocation: '/watch',
        routes: [
          GoRoute(
            path: '/home',
            builder: (_, _) => const Scaffold(body: Text('route:home')),
          ),
          GoRoute(
            path: '/watch',
            builder: (context, _) => TextButton(
              onPressed: () => popOrGo(context, '/home', history: h),
              child: const Text('Back'),
            ),
          ),
        ],
      );
      await tester.pumpWidget(MaterialApp.router(routerConfig: first));
      await tester.tap(find.text('Back'));
      await tester.pumpAndSettle();
      expect(find.text('route:home'), findsOneWidget);
      expect(h.backs, 1);
    });
  });
}
