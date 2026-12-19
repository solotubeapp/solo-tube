// AI explain: the ways into Premium (limit sheet, quota row, badge), the server
// asking an account to sign in again, a lost connection, the follow-up limit, the
// Send button and Close.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/features/explain/explain_button.dart';
import 'package:solo_tube/models/explain_dictation.dart';

import '../support/dictation_fakes.dart';

void main() {
  setUpAll(loadAppFonts);

  Future<FakeRepo> pumpButton(WidgetTester tester, {FakeRepo? repo, AuthKind auth = AuthKind.account, String translation = ''}) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final r = repo ?? FakeRepo();
    final local = await freshStore();
    await tester.pumpWidget(
      harness(
        local: local,
        repo: r,
        auth: FakeAuth(kind: auth),
        routed: true,
        child: Scaffold(
          body: Center(
            child: SizedBox(
              width: 180,
              child: AiExplainButton(
                videoId: 'vid00000001',
                at: 4,
                sentence: 'My daily commute costs more than my lunch.',
                translation: translation,
                focus: 'commute',
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return r;
  }

  Future<void> open(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('ai-explain-button')));
    await tester.pumpAndSettle();
  }

  const premiumRoute = 'route:premium AI explain';

  testWidgets('no Free uses left: "Try Premium free" opens Premium for AI explain', (tester) async {
    await pumpButton(tester, repo: FakeRepo()..explainFails = ExplainFailure.limit);
    await open(tester);
    await tester.tap(find.text('Try Premium free for 7 days'));
    await tester.pumpAndSettle();
    expect(find.text(premiumRoute), findsOneWidget);
    expect(find.text('You’ve used your 5 free AI explanations'), findsNothing);
  });

  testWidgets('the server asks a signed-in learner to sign in again: the sign-in prompt', (tester) async {
    await pumpButton(tester, repo: FakeRepo()..explainFails = ExplainFailure.signInRequired);
    await open(tester);
    expect(find.text('Sign in to use AI explain'), findsOneWidget);
  });

  testWidgets('no connection: a network message with the line\'s translation, and Try again', (tester) async {
    final repo = await pumpButton(tester, repo: FakeRepo()..explainError = StateError('offline'), translation: 'Tiền đi lại mỗi ngày.');
    await open(tester);
    expect(find.byKey(const ValueKey('explain-error')), findsOneWidget);
    expect(find.text('Tiền đi lại mỗi ngày.'), findsOneWidget, reason: 'the translation still helps');
    repo.explainError = null;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Ý chính:', findRichText: true), findsOneWidget);
  });

  testWidgets('the counter badge says one is left, and opens Premium', (tester) async {
    await pumpButton(tester, repo: FakeRepo()..freeUsed = 3); // 4 of 5 used after this one
    await open(tester);
    await tester.tap(find.text('1 free use left'));
    await tester.pumpAndSettle();
    expect(find.text(premiumRoute), findsOneWidget);
  });

  testWidgets('the quota row opens Premium', (tester) async {
    await pumpButton(tester);
    await open(tester);
    final row = find.byKey(const ValueKey('explain-quota'));
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.text(premiumRoute), findsOneWidget);
  });

  testWidgets('the Send button asks the typed question', (tester) async {
    final repo = await pumpButton(tester);
    await open(tester);
    await tester.enterText(find.byKey(const ValueKey('explain-ask')), 'Why "costs"?');
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('Send'));
    await tester.pumpAndSettle();
    expect(repo.followupCalls.single, startsWith('e1|Why "costs"?|'));
  });

  testWidgets('the server says no follow-ups are left: the field closes', (tester) async {
    final repo = await pumpButton(tester);
    await open(tester);
    repo.followupFails = ExplainFailure.followupLimit;
    await tester.enterText(find.byKey(const ValueKey('explain-ask')), 'One more?');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(find.byKey(const ValueKey('explain-ask')));
    expect(field.enabled, isFalse);
    expect(field.decoration?.hintText, 'No follow-up questions left');
    expect(find.text('Try again'), findsNothing, reason: 'nothing to retry');
  });

  testWidgets('Close closes the sheet', (tester) async {
    await pumpButton(tester);
    await open(tester);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('explain-ask')), findsNothing);
  });
}
