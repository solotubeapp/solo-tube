import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/features/shell/main_shell.dart';

void main() {
  // Android system Back (review round 4 #4): tabs keep no back stack, so Back on a tab
  // other than Home went straight out of the app.
  GoRouter router() => GoRouter(
    initialLocation: '/home',
    routes: [
      StatefulShellRoute.indexedStack(
        builder: (_, _, shell) => TabBackToHome(
          shell: shell,
          child: Scaffold(
            body: shell,
            bottomNavigationBar: Row(
              children: [
                for (final (i, name) in const [(0, 'Home'), (1, 'Clips'), (2, 'Words'), (3, 'Profile')])
                  TextButton(onPressed: () => shell.goBranch(i), child: Text('tab:$name')),
              ],
            ),
          ),
        ),
        branches: [
          for (final name in const ['home', 'clips', 'words', 'profile'])
            StatefulShellBranch(
              routes: [
                GoRoute(
                  path: '/$name',
                  builder: (context, _) => Column(
                    children: [
                      Text('page:$name'),
                      TextButton(onPressed: () => context.push('/$name/detail'), child: const Text('open')),
                    ],
                  ),
                  routes: [GoRoute(path: 'detail', builder: (_, _) => Text('page:$name-detail'))],
                ),
              ],
            ),
        ],
      ),
    ],
  );

  Future<bool> systemBack(WidgetTester tester) async {
    final handled = await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    return handled;
  }

  for (final tab in const ['Clips', 'Words', 'Profile']) {
    testWidgets('Back on $tab goes to Home; Back on Home leaves the app', (tester) async {
      await tester.pumpWidget(MaterialApp.router(routerConfig: router()));
      await tester.tap(find.text('tab:$tab'));
      await tester.pumpAndSettle();
      expect(find.text('page:${tab.toLowerCase()}'), findsOneWidget);

      expect(await systemBack(tester), isTrue, reason: 'handled in the app');
      expect(find.text('page:home'), findsOneWidget);

      expect(await systemBack(tester), isFalse, reason: 'Home: the system closes the app');
    });
  }

  testWidgets('a page opened inside a tab is popped first, then the tab goes Home', (tester) async {
    await tester.pumpWidget(MaterialApp.router(routerConfig: router()));
    await tester.tap(find.text('tab:Words'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('page:words-detail'), findsOneWidget);

    expect(await systemBack(tester), isTrue);
    expect(find.text('page:words'), findsOneWidget);
    expect(await systemBack(tester), isTrue);
    expect(find.text('page:home'), findsOneWidget);
  });
}
