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
import 'package:solo_tube/widgets/legal_line.dart';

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

  Future<void> pumpSignIn(WidgetTester tester, {bool light = false, Size size = const Size(390, 844), double textScale = 1}) async {
    await tester.runAsync(loadFonts);
    tester.view.physicalSize = size * 3;
    tester.view.devicePixelRatio = 3;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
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
  }

  Finder target(String page) => find.descendant(of: find.byKey(ValueKey('legal-$page')), matching: find.byType(GestureDetector));
  RenderParagraph sentence(WidgetTester tester) => tester.renderObject<RenderParagraph>(find.byKey(const ValueKey('legal-text')));
  List<LineMetrics> lineMetrics(RenderParagraph p) {
    final painter = TextPainter(text: p.text, textAlign: p.textAlign, textDirection: p.textDirection, textScaler: p.textScaler)..layout(maxWidth: p.size.width);
    addTearDown(painter.dispose);
    return painter.computeLineMetrics();
  }

  Rect wordRect(WidgetTester tester, String word) {
    final para = sentence(tester);
    final text = para.text.toPlainText();
    final at = text.indexOf(word);
    final boxes = para.getBoxesForSelection(TextSelection(baseOffset: at, extentOffset: at + word.length));
    return boxes.first.toRect().shift(para.localToGlobal(Offset.zero));
  }

  for (final light in [false, true]) {
    testWidgets('sign-in: Terms and Privacy Policy are links (${light ? 'light' : 'dark'})', (tester) async {
      await pumpSignIn(tester, light: light);
      expect(find.textContaining('By continuing you agree to our', findRichText: true), findsOneWidget);
      // Each name is its own link for screen readers (QA round 4 #13).
      for (final name in ['Terms', 'Privacy Policy']) {
        final node = tester.getSemantics(find.bySemanticsLabel(name)).getSemanticsData();
        expect(node.flagsCollection.isLink, isTrue, reason: name);
        expect(node.hasAction(SemanticsAction.tap), isTrue, reason: name);
      }
      // Full-size touch targets (QA round 6: 38x19 and 85x19) over the words.
      for (final (name, page) in [('Terms', SitePages.terms), ('Privacy Policy', SitePages.privacy)]) {
        final area = tester.getRect(target(page));
        expect(area.height, greaterThanOrEqualTo(44), reason: name);
        expect(area.width, greaterThanOrEqualTo(44), reason: name);
        final word = wordRect(tester, name);
        expect(area.center.dx, closeTo(word.center.dx, 0.5), reason: name);
        expect(area.center.dy, closeTo(word.center.dy, 0.5), reason: name);
        final c = word.center;
        for (final d in const [Offset(0, -21.5), Offset(0, 21.5), Offset(-21.5, 0), Offset(21.5, 0)]) {
          expect(touches(tester, target(page), c + d), isTrue, reason: '$name: a touch at $d from the center');
        }
      }
      tester.semantics.tap(find.semantics.byLabel('Privacy Policy'));
      await tester.pump();
      expect(opened, [Uri.parse('https://solotube-preview.web.app/privacy')]);
      opened.clear();
      await tester.tapAt(wordRect(tester, 'Terms').center);
      await tester.pump();
      expect(opened, [Uri.parse('https://solotube-preview.web.app/terms')]);
      await tester.tapAt(wordRect(tester, 'Policy').center);
      await tester.pump();
      expect(opened.last, Uri.parse('https://solotube-preview.web.app/privacy'));
      expect(tester.takeException(), isNull);
    });
  }

  // QA round 7 iPhone L5: the inline targets set the line height and padded the
  // words ("our  Terms  and"), and "Privacy Policy." sat alone about 45 px lower.
  for (final (size, scale) in [(const Size(390, 844), 1.0), (const Size(375, 667), 1.0), (const Size(320, 568), 1.0), (const Size(320, 568), 1.3)]) {
    testWidgets('sign-in at ${size.width.round()} wide, ${(scale * 100).round()}% text: the legal line reads as plain text', (tester) async {
      await pumpSignIn(tester, size: size, textScale: scale);
      final para = sentence(tester);
      final lines = lineMetrics(para);
      if (size.width >= 390 && scale == 1) expect(lines, hasLength(1), reason: 'the sentence fits one line on a 390 pt phone');
      // Every line the height of the text, no taller.
      for (final l in lines) {
        expect(l.height, closeTo(12 * scale * 1.6, 1), reason: 'line ${l.lineNumber}');
      }
      // The words keep their usual spacing: " Terms " is as wide as the text it is.
      final our = wordRect(tester, 'our');
      final terms = wordRect(tester, 'Terms');
      if ((our.top - terms.top).abs() < 1) expect(terms.left - our.right, lessThan(6 * scale), reason: 'one space between "our" and "Terms"');
      // "Privacy Policy." never sits alone on a line when "and" could share it.
      final and = wordRect(tester, 'and');
      final privacy = wordRect(tester, 'Privacy');
      expect(wordRect(tester, '.').top, closeTo(wordRect(tester, 'Policy').top, 1), reason: 'the period stays with the name');
      if (privacy.top > and.top + 1) {
        // Wrapped: only because the line was full.
        expect(lines, hasLength(greaterThanOrEqualTo(2)));
        expect(lines.first.width + privacy.width, greaterThan(para.size.width), reason: '"Privacy" did not fit on the line above');
      }
      for (final page in [SitePages.terms, SitePages.privacy]) {
        final area = tester.getRect(target(page));
        expect(area.shortestSide, greaterThanOrEqualTo(44));
        expect(area.right, lessThanOrEqualTo(size.width));
        expect(area.left, greaterThanOrEqualTo(0));
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('an unbounded width (a Row) lays the line out on one line', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark),
        home: const Scaffold(
          body: Center(child: Row(mainAxisSize: MainAxisSize.min, children: [LegalConsentLine(prefix: 'By joining you agree to our')])),
        ),
      ),
    );
    expect(find.textContaining('By joining you agree to our', findRichText: true), findsOneWidget);
    expect(lineMetrics(tester.renderObject<RenderParagraph>(find.byKey(const ValueKey('legal-text')))), hasLength(1));
    expect(tester.getRect(target(SitePages.terms)).height, greaterThanOrEqualTo(44));
    expect(tester.takeException(), isNull);
  });
}
