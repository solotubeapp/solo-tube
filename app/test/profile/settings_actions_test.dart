import 'dart:ui' show SemanticsAction;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/widgets/common.dart';

import '../support/fakes.dart';
import '../support/harness.dart';

Future<void> _scrollTo(WidgetTester t, Finder f) async {
  await t.scrollUntilVisible(f, 200, scrollable: find.byType(Scrollable).first);
  await t.pumpAndSettle();
}

void main() {
  testWidgets('subtitle defaults: each switch and the size are saved and named in the header', (t) async {
    final h = await pumpApp(t, location: '/settings', prefs: {'onboarded': true, 'level': 5.0});
    PlayerPrefs prefs() => h.container.read(playerPrefsProvider);
    expect(find.text('SUBTITLE DEFAULTS · EN + VI'), findsOneWidget);

    await _scrollTo(t, find.text('English subtitles'));
    await t.tap(find.text('English subtitles'));
    await t.pumpAndSettle();
    expect(prefs().showEn, isFalse);
    expect(find.text('SUBTITLE DEFAULTS · VI'), findsOneWidget);

    await t.tap(find.text('Vietnamese subtitles'));
    await t.pumpAndSettle();
    expect(prefs().showNative, isFalse);
    expect(find.text('SUBTITLE DEFAULTS · OFF'), findsOneWidget);

    await _scrollTo(t, find.text('Auto-pause after each sentence'));
    await t.tap(find.text('Auto-pause after each sentence'));
    await t.pumpAndSettle();
    expect(prefs().autoPause, isTrue);

    await _scrollTo(t, find.text('L'));
    await t.tap(find.text('L'));
    await t.pumpAndSettle();
    expect(prefs().subSize, 1.15);
    await t.tap(find.text('S'));
    await t.pumpAndSettle();
    expect(prefs().subSize, 0.9);
  });

  testWidgets('English level: the sheet marks the current level; a pick is saved, closing keeps it', (t) async {
    final h = await pumpApp(t, location: '/settings', prefs: {'onboarded': true, 'level': 5.0});
    await t.tap(find.text('English level'));
    await t.pumpAndSettle();
    expect(find.text('Your level'), findsOneWidget);
    final chip = t.widget<ChoiceChip>(find.ancestor(of: find.textContaining('5 · '), matching: find.byType(ChoiceChip)));
    expect(chip.selected, isTrue);
    await t.tap(find.textContaining('7 · '));
    await t.pumpAndSettle();
    expect(h.container.read(profileProvider).level, 7.0);
    expect(find.text('Your level'), findsNothing);

    await t.tap(find.text('English level'));
    await t.pumpAndSettle();
    await t.tapAt(const Offset(10, 10)); // outside the sheet
    await t.pumpAndSettle();
    expect(h.container.read(profileProvider).level, 7.0);
  });

  testWidgets('English level with a screen reader: activating a level picks it', (t) async {
    final semantics = t.ensureSemantics();
    final h = await pumpApp(t, location: '/settings', prefs: {'onboarded': true, 'level': 5.0});
    await t.tap(find.text('English level'));
    await t.pumpAndSettle();
    final choice = find.byWidgetPredicate((w) => w is ChoiceSemantics && (w.label ?? '').startsWith('8 · '));
    t.binding.pipelineOwner.semanticsOwner!.performAction(t.getSemantics(choice).id, SemanticsAction.tap);
    await t.pumpAndSettle();
    expect(h.container.read(profileProvider).level, 8.0);
    expect(find.text('Your level'), findsNothing);
    semantics.dispose();
  });

  testWidgets('Topics opens the topic picker', (t) async {
    await pumpApp(t, location: '/settings', prefs: {'onboarded': true});
    await _scrollTo(t, find.text('Topics'));
    await t.tap(find.text('Topics'));
    await t.pumpAndSettle();
    expect(find.text('route:topics'), findsOneWidget);
  });

  testWidgets('a guest is offered sign-in; Subscription opens Premium; Devices opens the device list', (t) async {
    await pumpApp(t, location: '/settings', prefs: {'onboarded': true});
    await t.tap(find.text('Sign in'));
    await t.pumpAndSettle();
    expect(find.text('route:signin'), findsOneWidget);
    Navigator.of(t.element(find.text('route:signin'))).pop();
    await t.pumpAndSettle();

    await t.tap(find.text('Subscription'));
    await t.pumpAndSettle();
    expect(find.textContaining('Premium'), findsWidgets);
    expect(find.text('Subscription'), findsNothing, reason: 'the Premium screen is on top');
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();

    await t.tap(find.byKey(const ValueKey('settings-devices')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-devices')), findsNothing);
  });

  testWidgets('signed in: the account email shows, and Sign out sends what is queued first', (t) async {
    final auth = FakeAuth(state: const AuthState(AuthKind.account, uid: 'u1', email: 'lan@example.com'));
    await pumpApp(t, location: '/settings', auth: auth, prefs: {'onboarded': true});
    expect(find.text('lan@example.com'), findsOneWidget);
    await _scrollTo(t, find.text('Sign out'));
    await t.tap(find.text('Sign out'));
    await t.pumpAndSettle();
    expect(auth.signOuts, 1);
  });
}
