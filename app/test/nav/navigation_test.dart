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
      expect(gate.redirect(location: '/words', uri: '/words', onboarded: false, languageChosen: true), '/welcome');
      expect(gate.redirect(location: '/welcome', uri: '/welcome', onboarded: false, languageChosen: true), isNull);
      expect(gate.redirect(location: '/onboarding/topics', uri: '/onboarding/topics', onboarded: false, languageChosen: true), isNull);
      // The router may send the finished learner Home first; the topics screen then
      // opens the link. Either order ends on the link.
      expect(gate.redirect(location: '/onboarding/topics', uri: '/onboarding/topics', onboarded: true, languageChosen: true), '/home');
      expect(gate.redirect(location: '/home', uri: '/home', onboarded: true, languageChosen: true), isNull);
      expect(gate.takePending(), '/words');
      expect(gate.takePending(), '/home', reason: 'only once');
    });

    test('the query of the link is kept; Home and the site root are not kept', () {
      final gate = OnboardingGate();
      gate.redirect(location: '/watch/abc', uri: '/watch/abc?t=30', onboarded: false, languageChosen: true);
      expect(gate.pending, '/watch/abc?t=30');
      gate.redirect(location: '/', uri: '/', onboarded: false, languageChosen: true);
      gate.redirect(location: '/home', uri: '/home', onboarded: false, languageChosen: true);
      expect(gate.takePending(), '/watch/abc?t=30');
    });

    test('onboarded learners are kept out of onboarding; links open directly', () {
      final gate = OnboardingGate();
      expect(gate.redirect(location: '/welcome', uri: '/welcome', onboarded: true, languageChosen: true), '/home');
      expect(gate.redirect(location: '/onboarding/level', uri: '/onboarding/level', onboarded: true, languageChosen: true), '/home');
      expect(gate.redirect(location: '/signin', uri: '/signin', onboarded: true, languageChosen: true), isNull);
      expect(gate.redirect(location: '/words', uri: '/words', onboarded: true, languageChosen: true), isNull);
      expect(gate.pending, isNull);
    });
  });

  group('onboarding gate: the native language comes first', () {
    String? go(OnboardingGate gate, String location, {bool chosen = false, bool onboarded = false}) =>
        gate.redirect(location: location, uri: location, onboarded: onboarded, languageChosen: chosen);

    test('a first run starts on the language picker, whatever link was opened', () {
      final gate = OnboardingGate();
      for (final path in ['/home', '/', '/words', '/welcome', '/onboarding/level', '/onboarding/topics']) {
        expect(go(gate, path), languagePickerPath, reason: path);
      }
      expect(go(gate, languagePickerPath), isNull, reason: 'the picker itself stays open');
      expect(go(gate, '/signin'), isNull, reason: 'sign-in links stay open');
      expect(go(gate, '/signin/code'), isNull);
      expect(gate.takePending(), '/words', reason: 'the link waits for onboarding to finish');
    });

    test('once a language is chosen, the first run starts on Welcome and the steps are open', () {
      final gate = OnboardingGate();
      expect(go(gate, '/home', chosen: true), '/welcome');
      expect(go(gate, '/watch/abc', chosen: true), '/welcome');
      for (final path in ['/welcome', languagePickerPath, '/onboarding/level', '/onboarding/topics', '/signin']) {
        expect(go(gate, path, chosen: true), isNull, reason: path);
      }
      expect(gate.takePending(), '/watch/abc');
    });

    test('onboarded learners skip it all, chosen or not (a profile from before the picker came first)', () {
      final gate = OnboardingGate();
      for (final chosen in [true, false]) {
        expect(go(gate, languagePickerPath, chosen: chosen, onboarded: true), '/home');
        expect(go(gate, '/welcome', chosen: chosen, onboarded: true), '/home');
        expect(go(gate, '/watch/abc', chosen: chosen, onboarded: true), isNull);
      }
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
