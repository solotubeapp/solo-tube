import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/core/onboarding_gate.dart';
import 'package:solo_tube/core/platform/legacy_hash.dart';
import 'package:solo_tube/widgets/nav.dart';

void main() {
  group('old hash links become path links', () {
    final base = Uri.parse('https://solotube.example/');

    test('routes and their query move from the fragment to the path', () {
      expect(legacyHashTarget('#/words', base).toString(), 'https://solotube.example/words');
      expect(legacyHashTarget('#/watch/abc_123?t=12', base).toString(), 'https://solotube.example/watch/abc_123?t=12');
      expect(legacyHashTarget('#/search?q=new%20york', base).toString(), 'https://solotube.example/search?q=new%20york');
      expect(legacyHashTarget('#/', base).toString(), 'https://solotube.example/');
    });

    test('a nested base href is kept', () {
      expect(legacyHashTarget('#/channel/UC1', Uri.parse('https://host/app/')).toString(), 'https://host/app/channel/UC1');
    });

    test('anything that is not a hash route is left alone', () {
      expect(legacyHashTarget('', base), isNull);
      expect(legacyHashTarget('#section', base), isNull);
    });
  });

  group('onboarding gate', () {
    test('a link opened before onboarding is opened when onboarding ends, once', () {
      final gate = OnboardingGate();
      expect(gate.redirect(location: '/words', uri: '/words', onboarded: false), '/welcome');
      expect(gate.redirect(location: '/welcome', uri: '/welcome', onboarded: false), isNull);
      expect(gate.redirect(location: '/onboarding/topics', uri: '/onboarding/topics', onboarded: false), isNull);
      // The router may send the finished learner Home first; the topics screen then
      // opens the link. Either order ends on the link.
      expect(gate.redirect(location: '/onboarding/topics', uri: '/onboarding/topics', onboarded: true), '/home');
      expect(gate.redirect(location: '/home', uri: '/home', onboarded: true), isNull);
      expect(gate.takePending(), '/words');
      expect(gate.takePending(), '/home', reason: 'only once');
    });

    test('the query of the link is kept; Home and the site root are not kept', () {
      final gate = OnboardingGate();
      gate.redirect(location: '/watch/abc', uri: '/watch/abc?t=30', onboarded: false);
      expect(gate.pending, '/watch/abc?t=30');
      gate.redirect(location: '/', uri: '/', onboarded: false);
      gate.redirect(location: '/home', uri: '/home', onboarded: false);
      expect(gate.takePending(), '/watch/abc?t=30');
    });

    test('onboarded learners are kept out of onboarding; links open directly', () {
      final gate = OnboardingGate();
      expect(gate.redirect(location: '/welcome', uri: '/welcome', onboarded: true), '/home');
      expect(gate.redirect(location: '/onboarding/level', uri: '/onboarding/level', onboarded: true), '/home');
      expect(gate.redirect(location: '/signin', uri: '/signin', onboarded: true), isNull);
      expect(gate.redirect(location: '/words', uri: '/words', onboarded: true), isNull);
      expect(gate.pending, isNull);
    });
  });

  group('Back from a screen opened by a link', () {
    Widget app(GoRouter router) => MaterialApp.router(routerConfig: router);

    testWidgets('popOrGo pops when there is a page behind, else goes to the fallback', (tester) async {
      final router = GoRouter(
        initialLocation: '/streak',
        routes: [
          GoRoute(
            path: '/home',
            builder: (_, _) => const Scaffold(body: Text('route:home')),
          ),
          GoRoute(
            path: '/streak',
            builder: (context, _) => Scaffold(
              body: Column(
                children: [
                  TextButton(onPressed: () => popOrGo(context, '/home'), child: const Text('Back')),
                  TextButton(onPressed: () => context.push('/streak'), child: const Text('Again')),
                ],
              ),
            ),
          ),
        ],
      );
      await tester.pumpWidget(app(router));
      await tester.tap(find.text('Again'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Back').last);
      await tester.pumpAndSettle();
      expect(router.routerDelegate.currentConfiguration.uri.path, '/streak', reason: 'popped back to the first page');
      await tester.tap(find.text('Back'));
      await tester.pumpAndSettle();
      expect(find.text('route:home'), findsOneWidget);
    });
  });
}
