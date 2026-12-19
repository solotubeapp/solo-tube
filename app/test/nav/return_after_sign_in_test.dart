import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/core/onboarding_gate.dart';

void main() {
  group('returnAfterSignIn (review #30)', () {
    test('the screen that sent the learner to sign in opens again, once', () {
      final gate = OnboardingGate();
      gate.returnAfterSignIn('/premium?buy=p6');
      expect(gate.takePending(), '/premium?buy=p6');
      expect(gate.takePending(), '/home');
    });

    test('a sign-in much later starts from Home', () {
      var now = DateTime(2026, 12, 19, 10);
      final gate = OnboardingGate()..clock = () => now;
      gate.returnAfterSignIn('/premium?buy=p6');
      now = now.add(OnboardingGate.returnWindow + const Duration(minutes: 1));
      expect(gate.takePending(), '/home');
    });

    test('a deep link kept by onboarding has no time limit', () {
      var now = DateTime(2026, 12, 19, 10);
      final gate = OnboardingGate()..clock = () => now;
      gate.returnAfterSignIn('/premium?buy=p6');
      gate.redirect(location: '/watch/abc', uri: '/watch/abc', onboarded: false, languageChosen: true);
      now = now.add(const Duration(hours: 2));
      expect(gate.takePending(), '/watch/abc');
    });
  });
}
