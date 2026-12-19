import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/core/site_links.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/features/auth/sign_in_screen.dart';
import 'package:solo_tube/theme/app_theme.dart';

import '../support/fakes.dart';
import '../support/harness.dart' show loadFonts;
import '../support/touch_area.dart';

/// Review #9: the documents the learner agrees to can be opened from sign-in.
void main() {
  final opened = <Uri>[];
  late Future<bool> Function(Uri) original;
  setUp(() {
    opened.clear();
    original = externalUrlOpener;
    externalUrlOpener = (u) async {
      opened.add(u);
      return true;
    };
  });
  tearDown(() => externalUrlOpener = original);

  for (final light in [false, true]) {
    testWidgets('sign-in: Terms and Privacy Policy are links (${light ? 'light' : 'dark'})', (tester) async {
      await tester.runAsync(loadFonts);
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final local = LocalStore(await SharedPreferences.getInstance());
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            localStoreProvider.overrideWithValue(local),
            authServiceProvider.overrideWithValue(FakeAuth()),
            repositoryProvider.overrideWithValue(FakeRepo()),
          ],
          child: MaterialApp(theme: buildTheme(light ? Brightness.light : Brightness.dark), home: const SignInScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('By continuing you agree to our', findRichText: true), findsOneWidget);
      // Each name is its own link for screen readers (QA round 4 #13).
      for (final name in ['Terms', 'Privacy Policy']) {
        final node = tester.getSemantics(find.bySemanticsLabel(name)).getSemanticsData();
        expect(node.flagsCollection.isLink, isTrue, reason: name);
        expect(node.hasAction(SemanticsAction.tap), isTrue, reason: name);
      }
      // Full-size touch targets (QA round 6: 38x19 and 85x19), on one baseline with the words.
      for (final name in ['Terms', 'Privacy Policy']) {
        final target = find.ancestor(of: find.text(name), matching: find.byType(GestureDetector)).first;
        expect(tester.getSize(target).height, greaterThanOrEqualTo(44), reason: name);
        expect(tester.getSize(target).width, greaterThanOrEqualTo(44), reason: name);
        expectTouchArea(tester, find.text(name), target, wide: true, reason: name);
      }
      final paragraph = tester.renderObject<RenderParagraph>(find.textContaining('By continuing you agree to our', findRichText: true));
      final words = paragraph.localToGlobal(Offset(0, paragraph.computeDistanceToActualBaseline(TextBaseline.alphabetic))).dy;
      final terms = tester.renderObject<RenderParagraph>(find.text('Terms'));
      final linkBaseline = terms.localToGlobal(Offset(0, terms.computeDistanceToActualBaseline(TextBaseline.alphabetic))).dy;
      expect(linkBaseline, closeTo(words, 0.5), reason: 'the link sits on the line of the words');
      tester.semantics.tap(find.semantics.byLabel('Privacy Policy'));
      await tester.pump();
      expect(opened, [Uri.parse('https://solotube-preview.web.app/privacy')]);
      opened.clear();
      await tester.tapOnText(find.textRange.ofSubstring('Terms'));
      await tester.pump();
      expect(opened, [Uri.parse('https://solotube-preview.web.app/terms')]);
      await tester.tapOnText(find.textRange.ofSubstring('Privacy Policy'));
      await tester.pump();
      expect(opened.last, Uri.parse('https://solotube-preview.web.app/privacy'));
      expect(tester.takeException(), isNull);
    });
  }
}
