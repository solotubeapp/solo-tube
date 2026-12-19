import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/core/growth.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/data/repository.dart';
import 'package:solo_tube/features/premium/premium_screen.dart';
import 'package:solo_tube/features/translate/pronouncer.dart';
import 'package:solo_tube/features/translate/translate_limit.dart';
import 'package:solo_tube/features/translate/word_sheet.dart';
import 'package:solo_tube/models/explain_dictation.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/models/premium.dart';
import 'package:solo_tube/theme/app_theme.dart';

import '../growth/fakes.dart' show FakeGrowth;
import '../support/fake_audio.dart';
import '../support/harness.dart' show loadFonts;

/// Translations count until [limit]; then the server says the day's are used up.
class LimitRepo implements SoloRepository {
  LimitRepo({this.used = 0});
  final int limit = 20;
  int used;
  final translated = <String>[];
  final events = <String>[];

  @override
  Future<TranslateResult> translate(String word, String lang) async {
    if (used >= limit) throw TranslateLimitException(TranslationQuota(used: used, limit: limit));
    used++;
    translated.add(word);
    return TranslateResult(
      DictEntry(lemma: word, ipaUs: '', ipaUk: '', pos: 'noun', meaning: 'nghĩa', definition: '', tip: ''),
      TranslationQuota(used: used, limit: limit),
    );
  }

  @override
  Future<void> sendEvents(String batchId, List<Map<String, Object?>> events) async {}

  @override
  bool get syncsLearnerState => false;

  @override
  Future<ExplainQuota> explainQuota() async => const ExplainQuota(premium: false, freeLimit: 5, freeUsed: 0);

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

Future<ProviderContainer> pumpSheet(WidgetTester t, LimitRepo repo, {bool light = false, bool invites = true, List<Override> overrides = const []}) async {
  await t.runAsync(loadFonts);
  t.view.physicalSize = const Size(390 * 3, 844 * 3);
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  SharedPreferences.setMockInitialValues({});
  final local = await LocalStore.open();
  final c = ProviderContainer(
    overrides: [
      localStoreProvider.overrideWithValue(local),
      repositoryProvider.overrideWithValue(repo),
      pronouncerProvider.overrideWithValue(Pronouncer(clips: FakeClips(), speech: FakeSpeech())),
      growthRepositoryProvider.overrideWithValue(FakeGrowth(online: invites)),
      ...overrides,
    ],
  );
  addTearDown(c.dispose);
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (context, _) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                builder: (_) => const WordSheet(word: 'commute', sentence: 'My daily commute is long.', videoId: 'v1', at: 3),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
      GoRoute(
        path: '/premium',
        builder: (_, s) => PremiumScreen(feature: s.uri.queryParameters['feature'] ?? ''),
      ),
      GoRoute(
        path: '/invite',
        builder: (_, _) => const Scaffold(body: Text('route:invite')),
      ),
    ],
  );
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: c,
      child: MaterialApp.router(
        theme: buildTheme(Brightness.light),
        darkTheme: buildTheme(Brightness.dark),
        themeMode: light ? ThemeMode.light : ThemeMode.dark,
        routerConfig: router,
      ),
    ),
  );
  await t.tap(find.text('open'));
  await t.pumpAndSettle();
  return c;
}

void main() {
  testWidgets('a translation under the limit shows the word and updates the count', (t) async {
    final repo = LimitRepo(used: 4);
    final c = await pumpSheet(t, repo);
    expect(find.text('nghĩa'), findsOneWidget);
    expect(repo.translated, ['commute']);
    expect(c.read(translationQuotaProvider)!.used, 5);
  });

  group('a warning before the wall (review #26)', () {
    testWidgets('16th translation: no count yet', (t) async {
      await pumpSheet(t, LimitRepo(used: 15));
      expect(find.byKey(const ValueKey('translations-left')), findsNothing);
    });

    for (final light in [false, true]) {
      testWidgets('17th: "3 free translations left today", which opens Premium (${light ? 'light' : 'dark'})', (t) async {
        await pumpSheet(t, LimitRepo(used: 16), light: light);
        expect(find.text('3 free translations left today'), findsOneWidget);
        await t.tap(find.byKey(const ValueKey('translations-left')));
        await t.pumpAndSettle();
        expect(find.byType(PremiumScreen), findsOneWidget);
      });
    }

    testWidgets('19th: "1 free translation left today"', (t) async {
      await pumpSheet(t, LimitRepo(used: 18));
      expect(find.text('1 free translation left today'), findsOneWidget);
    });

    testWidgets('20th: says it was the last one (QA round 4 #17)', (t) async {
      await pumpSheet(t, LimitRepo(used: 19));
      expect(find.text('nghĩa'), findsOneWidget, reason: 'the 20th still translates');
      expect(find.text('That was your last free translation today'), findsOneWidget);
    });

    test('the bonus counts; Premium and unknown quotas say nothing', () {
      expect(translationsLeft(const TranslationQuota(used: 20, limit: 20, bonus: 2)), 2);
      expect(translationsLeft(const TranslationQuota(used: 17, limit: 20)), 3);
      expect(translationsLeft(const TranslationQuota(used: 3, limit: 20, premium: true)), isNull);
      expect(translationsLeft(null), isNull);
    });
  });

  for (final light in [false, true]) {
    testWidgets('the 21st word: LimitTranslate sheet, then Premium (${light ? 'light' : 'dark'})', (t) async {
      final repo = LimitRepo(used: 20);
      final c = await pumpSheet(t, repo, light: light);
      expect(find.byKey(const ValueKey('translate-limit')), findsOneWidget);
      expect(find.text('You’ve used today’s 20 free translations'), findsOneWidget);
      expect(find.text('20 / 20'), findsOneWidget);
      expect(find.text('Wait until tomorrow'), findsOneWidget);
      expect(find.text('20 new translations at 00:00'), findsOneWidget);
      expect(find.text('Invite a friend, get +100'), findsOneWidget);
      expect(c.read(translationQuotaProvider)!.reached, isTrue);

      await t.tap(find.text('Try Premium free for 7 days'));
      await t.pumpAndSettle();
      expect(find.descendant(of: find.byKey(const ValueKey('premium-highlight')), matching: find.textContaining('translations')), findsOneWidget);
    });
  }

  testWidgets('with a referral screen, invite a friend is offered', (t) async {
    await pumpSheet(t, LimitRepo(used: 20));
    await t.tap(find.text('Invite a friend, get +100'));
    await t.pumpAndSettle();
    expect(find.text('route:invite'), findsOneWidget);
  });

  testWidgets('the web preview (no invites there): no dead-end invite offer (QA round 5 Android L4)', (t) async {
    await pumpSheet(t, LimitRepo(used: 20), invites: false);
    expect(find.byKey(const ValueKey('translate-limit')), findsOneWidget);
    expect(find.text('Invite a friend, get +100'), findsNothing);
    expect(find.text('Try Premium free for 7 days'), findsOneWidget);
    expect(find.text('Wait until tomorrow'), findsOneWidget);
  });

  testWidgets('wait until tomorrow closes the sheet', (t) async {
    await pumpSheet(t, LimitRepo(used: 20));
    await t.tap(find.text('Wait until tomorrow'));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('translate-limit')), findsNothing);
  });
}
