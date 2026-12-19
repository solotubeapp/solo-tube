import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/features/onboarding/level_screen.dart';
import 'package:solo_tube/features/onboarding/topics_screen.dart';
import 'package:solo_tube/features/onboarding/welcome_screen.dart';
import 'package:solo_tube/features/seasonal/seasonal_controller.dart';
import 'package:solo_tube/l10n/onboarding_strings.dart';
import 'package:solo_tube/models/level.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/theme/app_theme.dart';

import '../support/fakes.dart';
import '../support/harness.dart' show loadFonts;

/// Owner, round 6: the language picker comes first, and the app's introduction and
/// the rest of onboarding follow the language picked.
void main() {
  const vi = ViOnboardingStrings();
  const en = EnOnboardingStrings();
  const chosenVi = {'native_lang': 'vi', 'native_lang_chosen': true};

  group('OnboardingStrings', () {
    test('Vietnamese for vi; English for anything else (and before a language is picked)', () {
      expect(OnboardingStrings.of('vi'), isA<ViOnboardingStrings>());
      expect(OnboardingStrings.of('ja'), isA<EnOnboardingStrings>());
      expect(OnboardingStrings.of(null), isA<EnOnboardingStrings>());
      expect(vi.code, 'vi');
      expect(en.code, 'en');
    });

    List<String> all(OnboardingStrings s) => [
      s.back,
      s.continueLabel,
      s.stepOf(1, 2),
      s.languageTitle,
      s.languageSubtitle,
      s.comingSoon,
      s.chooseLanguage,
      s.changeLanguage,
      s.welcomeHeadline,
      s.welcomeBody,
      s.getStarted,
      s.haveAccount,
      s.demoBadge,
      s.demoPartOfSpeech,
      s.demoSave,
      s.levelTitle,
      s.levelSubtitle,
      s.levelLow,
      s.levelHigh,
      s.levelSuits,
      s.levelButton(3),
      s.topicsTitle,
      s.topicsSubtitle,
      s.topicsCount(4),
      s.pickAtLeast(3),
      s.signInTitle,
      s.signInSubtitle,
      s.continueWithApple,
      s.continueWithGoogle,
      s.orUseEmail,
      s.sendCode,
      s.signInUnavailable,
      s.continueAsGuest,
      s.invalidEmail,
      s.somethingWentWrong,
      s.legalPrefix,
      s.legalTerms,
      s.legalAnd,
      s.legalPrivacy,
      s.opensInBrowser,
      s.otpTitle,
      s.otpSubtitle('a@b.c'),
      s.verify,
      s.resendCode,
      s.codeSent,
    ];

    test('every Vietnamese string is translated (none left in English) and none is empty', () {
      final v = all(vi), e = all(en);
      for (var i = 0; i < v.length; i++) {
        expect(v[i].trim(), isNotEmpty);
        expect(v[i], isNot(e[i]), reason: 'not translated: ${e[i]}');
      }
    });

    test('every level and every topic has its Vietnamese words', () {
      for (var n = 1; n <= 10; n++) {
        expect(vi.levelHeading(n), startsWith('Cấp độ $n · '));
        expect(vi.levelDesc(n), isNot(LevelInfo.of(n).desc));
        expect(vi.levelSample(n), isNot(LevelInfo.of(n).sample));
        expect(en.levelHeading(n), 'Level $n · ${LevelInfo.of(n).title}');
        expect(en.levelDesc(n), LevelInfo.of(n).desc);
        expect(en.levelSample(n), LevelInfo.of(n).sample);
      }
      expect(vi.levelDesc(0), vi.levelDesc(1), reason: 'out-of-range levels are clamped');
      expect(vi.levelDesc(11), vi.levelDesc(10));
      for (final t in Topic.all) {
        expect(vi.topicName(t), isNot(t.name), reason: t.slug);
        expect(en.topicName(t), t.name);
      }
      expect(vi.topicName(const Topic(7, 'tv', 'TV Shows')), 'TV Shows', reason: 'an unknown topic keeps its name');
    });

    test('the demo subtitle: the translated line is in the native language; English falls back to the one offered', () {
      expect(vi.demoTranslation, 'Tiền đi lại mỗi ngày còn đắt hơn bữa trưa của tôi.');
      expect(en.demoTranslation, vi.demoTranslation);
      expect(en.demoMeaning, vi.demoMeaning);
    });
  });

  group('providers', () {
    Future<ProviderContainer> container(Map<String, Object> prefs) async {
      SharedPreferences.setMockInitialValues(prefs);
      final local = LocalStore(await SharedPreferences.getInstance());
      final c = ProviderContainer(overrides: [localStoreProvider.overrideWithValue(local)]);
      addTearDown(c.dispose);
      return c;
    }

    test('onboarding follows the language once chosen; sign-in too, until onboarding is finished', () async {
      final c = await container({});
      expect(c.read(onboardingStringsProvider).code, 'en', reason: 'nothing chosen yet');
      await c.read(profileProvider.notifier).chooseNativeLang('vi');
      expect(c.read(onboardingStringsProvider).code, 'vi');
      expect(c.read(signInStringsProvider).code, 'vi');
      await c.read(profileProvider.notifier).completeOnboarding();
      expect(c.read(signInStringsProvider).code, 'en', reason: 'the app itself is English');
      expect(c.read(onboardingStringsProvider).code, 'vi');
    });

    test('a native language changed later (Settings, an account) keeps working', () async {
      final c = await container({...chosenVi, 'onboarded': true});
      await c.read(profileProvider.notifier).setNativeLang('ja');
      expect(c.read(profileProvider).nativeLang, 'ja');
      expect(c.read(onboardingStringsProvider).code, 'en', reason: 'no Japanese strings yet: English');
      await c
          .read(profileProvider.notifier)
          .adoptServer(const UserProfile(id: 'u', isAnonymous: false, nativeLang: 'vi', level: 3, topics: [1, 2, 3], onboarded: true));
      expect(c.read(profileProvider).nativeLangChosen, isTrue);
      expect(c.read(onboardingStringsProvider).code, 'vi');
    });

    test('a reset forgets the choice: the next run starts on the picker again', () async {
      final c = await container(chosenVi);
      expect(c.read(profileProvider).nativeLangChosen, isTrue);
      await c.read(profileProvider.notifier).reset();
      expect(c.read(profileProvider).nativeLangChosen, isFalse);
    });
  });

  Future<GoRouter> pump(WidgetTester t, Widget screen, {Map<String, Object> prefs = chosenVi, Size size = const Size(390, 844), double scale = 1}) async {
    await t.runAsync(loadFonts);
    t.view.physicalSize = size * 3;
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    if (scale != 1) {
      t.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    }
    SharedPreferences.setMockInitialValues(prefs);
    final local = LocalStore(await SharedPreferences.getInstance());
    Widget page(String name) => Scaffold(body: Text('route:$name'));
    final router = GoRouter(
      initialLocation: '/home',
      routes: [
        GoRoute(path: '/home', builder: (_, _) => page('home')),
        GoRoute(path: '/screen', builder: (_, _) => screen),
        GoRoute(path: '/onboarding/language', builder: (_, _) => page('language')),
        GoRoute(path: '/onboarding/level', builder: (_, _) => page('level')),
        GoRoute(path: '/onboarding/topics', builder: (_, _) => page('topics')),
        GoRoute(path: '/signin', builder: (_, _) => page('signin')),
        GoRoute(path: '/profile', builder: (_, _) => page('profile')),
      ],
    );
    addTearDown(router.dispose);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          localStoreProvider.overrideWithValue(local),
          authServiceProvider.overrideWithValue(FakeAuth()),
          repositoryProvider.overrideWithValue(FakeRepo()),
          seasonalPreviewProvider.overrideWithValue('none'),
        ],
        child: MaterialApp.router(theme: buildTheme(Brightness.dark), routerConfig: router),
      ),
    );
    router.push('/screen');
    await t.pumpAndSettle();
    return router;
  }

  /// Every word of [text] sits on one line, and nothing is cut.
  void expectWordsWhole(WidgetTester tester, Finder text) {
    final paragraph = tester.renderObject<RenderParagraph>(find.descendant(of: text, matching: find.byType(RichText)));
    final s = paragraph.text.toPlainText();
    // Split at plain spaces only: words joined by no-break spaces stay together.
    for (final m in RegExp(r'[^ \n]+').allMatches(s)) {
      final boxes = paragraph.getBoxesForSelection(TextSelection(baseOffset: m.start, extentOffset: m.end));
      expect(boxes.map((b) => b.top.round()).toSet(), hasLength(1), reason: '"${m.group(0)}" in "$s" is broken across lines');
    }
    expect(paragraph.didExceedMaxLines, isFalse, reason: '"$s" is cut off');
  }

  group('Welcome in Vietnamese', () {
    testWidgets('headline, story, buttons and the demo; the subtitle\'s English line stays English', (t) async {
      final handle = t.ensureSemantics();
      await pump(t, const WelcomeScreen());
      expect(find.text(vi.welcomeHeadline), findsOneWidget);
      expect(find.text(vi.welcomeBody), findsOneWidget);
      expect(find.text('Bắt đầu'), findsOneWidget);
      expect(find.text('Tôi đã có tài khoản'), findsOneWidget);
      expect(find.text('B1 · Vừa sức'), findsOneWidget);
      expect(find.textContaining('danh từ', findRichText: true), findsOneWidget);
      expect(find.text('+ Lưu từ'), findsOneWidget);
      expect(find.textContaining('costs more than my lunch.', findRichText: true), findsOneWidget);
      expect(find.text('Tiền đi lại mỗi ngày còn đắt hơn bữa trưa của tôi.'), findsOneWidget);
      expect(find.text('Get started'), findsNothing);
      expect(find.bySemanticsLabel('Đổi ngôn ngữ, Tiếng Việt'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('Get started opens the level step (the language is behind it)', (t) async {
      await pump(t, const WelcomeScreen());
      await t.tap(find.text('Bắt đầu'));
      await t.pumpAndSettle();
      expect(find.text('route:level'), findsOneWidget);
    });

    testWidgets('"I already have an account" opens sign-in; the chip opens the picker', (t) async {
      final router = await pump(t, const WelcomeScreen());
      await t.tap(find.text('Tôi đã có tài khoản'));
      await t.pumpAndSettle();
      expect(find.text('route:signin'), findsOneWidget);
      router.pop();
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('welcome-language')));
      await t.pumpAndSettle();
      expect(find.text('route:language'), findsOneWidget);
    });

    testWidgets('320x568 at 130%: the chip shows its icon alone, still named for screen readers', (t) async {
      final handle = t.ensureSemantics();
      await pump(t, const WelcomeScreen(), size: const Size(320, 568), scale: 1.3);
      expect(t.takeException(), isNull);
      expect(find.descendant(of: find.byKey(const ValueKey('welcome-language')), matching: find.text('Tiếng Việt')), findsNothing);
      expect(find.bySemanticsLabel('Đổi ngôn ngữ, Tiếng Việt'), findsOneWidget);
      final chip = t.getSize(find.byKey(const ValueKey('welcome-language')));
      expect(chip.width, greaterThanOrEqualTo(48));
      expect(chip.height, greaterThanOrEqualTo(48));
      handle.dispose();
    });

    testWidgets('390 wide: the chip names the language', (t) async {
      await pump(t, const WelcomeScreen());
      expect(find.descendant(of: find.byKey(const ValueKey('welcome-language')), matching: find.text('Tiếng Việt')), findsOneWidget);
    });
  });

  group('Level in Vietnamese', () {
    testWidgets('title, scale ends, the level card and step header', (t) async {
      final handle = t.ensureSemantics();
      await pump(t, const LevelScreen());
      expect(find.text(vi.levelTitle), findsOneWidget);
      expect(find.text('Mới bắt đầu'), findsOneWidget);
      expect(find.text('Lưu loát'), findsOneWidget);
      expect(find.text('Cấp độ 5 · Trung cấp'), findsOneWidget);
      expect(find.text(vi.levelDesc(5)), findsOneWidget);
      expect(find.text('Video hợp với trình độ này'), findsOneWidget);
      expect(find.text('Bước 1/2'), findsOneWidget);
      expect(find.byTooltip('Quay lại'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp(r'^Cấp độ 7\b')), findsOneWidget);
      await t.tap(find.text('7'));
      await t.pumpAndSettle();
      expect(find.text('Cấp độ 7 · Trên trung cấp'), findsOneWidget);
      await t.tap(find.text('Tiếp tục'));
      await t.pumpAndSettle();
      expect(find.text('route:topics'), findsOneWidget);
      handle.dispose();
    });

    for (final (size, scale) in const [(Size(320, 568), 1.0), (Size(320, 568), 1.3), (Size(360, 640), 1.3)]) {
      testWidgets('${size.width.round()}x${size.height.round()} at ${(scale * 100).round()}%: every level\'s words fit', (t) async {
        await pump(t, const LevelScreen(), size: size, scale: scale);
        for (var n = 1; n <= 10; n++) {
          await t.ensureVisible(find.text('$n'));
          await t.pumpAndSettle();
          await t.tap(find.text('$n'));
          await t.pumpAndSettle();
          expect(t.takeException(), isNull, reason: 'level $n');
          final heading = find.text(vi.levelHeading(n));
          await t.ensureVisible(heading);
          expectWordsWhole(t, heading);
          await t.ensureVisible(find.text(vi.levelSample(n)));
          expect(t.takeException(), isNull, reason: 'level $n');
        }
        expect(t.getRect(find.text('Tiếp tục')).bottom, lessThanOrEqualTo(size.height));
      });
    }
  });

  group('Topics in Vietnamese', () {
    testWidgets('title, names, count and button; Continue ends onboarding', (t) async {
      final router = await pump(t, const TopicsScreen(), prefs: {...chosenVi, 'topics': <String>[]});
      expect(find.text(vi.topicsTitle), findsOneWidget);
      expect(find.text('Bước 2/2'), findsOneWidget);
      expect(find.text('Chọn ít nhất 3 chủ đề'), findsOneWidget);
      expect(find.text('Đã chọn 0 · đổi lúc nào cũng được trong Profile'), findsOneWidget);
      for (final name in [for (final id in [5, 9, 10]) vi.topicTileName(Topic.all.firstWhere((t) => t.id == id))]) {
        await t.ensureVisible(find.text(name));
        await t.tap(find.text(name));
        await t.pump();
      }
      await t.pumpAndSettle();
      expect(find.text('Đã chọn 3 · đổi lúc nào cũng được trong Profile'), findsOneWidget);
      await t.tap(find.text('Tiếp tục'));
      await t.pumpAndSettle();
      expect(router.routerDelegate.currentConfiguration.uri.path, '/home');
    });

    testWidgets('Settings keeps the app\'s English, whatever the native language', (t) async {
      await pump(
        t,
        const TopicsScreen(editing: true),
        prefs: {
          ...chosenVi,
          'onboarded': true,
          'topics': ['1', '2', '3'],
        },
      );
      expect(find.text('What do you like to watch?'), findsOneWidget);
      expect(find.text('Business & Startup'), findsOneWidget);
      expect(find.text('Kinh doanh & Khởi nghiệp'), findsNothing);
      expect(find.text('3 selected'), findsOneWidget);
    });

    for (final (size, scale) in const [(Size(320, 568), 1.0), (Size(320, 658), 1.3), (Size(360, 640), 1.3), (Size(390, 844), 1.0)]) {
      testWidgets('${size.width.round()}x${size.height.round()} at ${(scale * 100).round()}%: every name whole, in at most two lines', (t) async {
        await pump(t, const TopicsScreen(), size: size, scale: scale);
        final scrollable = find.byType(Scrollable).first;
        for (final topic in Topic.all) {
          final name = find.text(vi.topicTileName(topic));
          await t.scrollUntilVisible(name, 120, scrollable: scrollable);
          await t.pump();
          expectWordsWhole(t, name);
          final lineHeight = 14 * scale * 1.25;
          expect(t.getSize(name).height, lessThanOrEqualTo(2 * lineHeight + 1), reason: '${vi.topicName(topic)}: two lines at most');
        }
        expect(t.takeException(), isNull);
      });
    }

    testWidgets('screen readers hear the plain name', (t) async {
      final handle = t.ensureSemantics();
      await pump(t, const TopicsScreen());
      expect(find.bySemanticsLabel('Kinh doanh & Khởi nghiệp'), findsOneWidget);
      expect(find.text('Kinh\u00A0doanh & Khởi\u00A0nghiệp'), findsOneWidget);
      handle.dispose();
    });

    test('tile names are the names, with words joined by no-break spaces', () {
      for (final topic in Topic.all) {
        expect(vi.topicTileName(topic).replaceAll('\u00A0', ' '), vi.topicName(topic));
        expect(en.topicTileName(topic), topic.name);
      }
    });

    test('TopicGridLayout: one column when a name would not fit a half-width tile', () {
      // A name of one very long word can never fit a narrow tile.
      expect(TopicGridLayout.of(342, TextScaler.noScaling, names: ['Supercalifragilisticexpialidocious-and-more']).columns, 1);
      expect(TopicGridLayout.of(342, TextScaler.noScaling, names: ['Travel']).columns, 2);
      expect(TopicGridLayout.of(272, const TextScaler.linear(1.3), names: ['Travel']).columns, 1, reason: 'the width rule still holds');
    });
  });
}
