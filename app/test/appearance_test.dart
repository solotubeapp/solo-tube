import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/core/appearance.dart';
import 'package:solo_tube/core/entitlements.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/features/dictation/limit_sheet.dart';
import 'package:solo_tube/features/translate/word_sheet.dart';
import 'package:solo_tube/features/words/word_detail_sheet.dart';
import 'package:solo_tube/features/words/word_limit_sheet.dart';
import 'package:solo_tube/models/discover_models.dart';
import 'package:solo_tube/models/explain_dictation.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/models/profile_models.dart';
import 'package:solo_tube/theme/app_theme.dart';
import 'package:solo_tube/theme/colors.dart';

import 'discover/fakes.dart' show card, inboxItem;
import 'discover/screens_test.dart' show ScreensRepo, cityId, pump;
import 'profile/channel_page_test.dart' show ChannelRepo;
import 'profile/profile_screen_test.dart' show ProfileRepo;
import 'support/contrast.dart';
import 'support/fakes.dart';
import 'support/harness.dart';

void main() {
  final now = DateTime(2026, 12, 18, 9);

  group('palette', () {
    test('light text is #212121, never #0F0F0F; backgrounds are near-white', () {
      expect(StPalette.light.text, const Color(0xFF212121));
      for (final c in [StPalette.light.bg, StPalette.light.surface, StPalette.light.sheet]) {
        expect(c.computeLuminance(), greaterThan(0.85), reason: '$c');
      }
      expect(StPalette.dark.bg, const Color(0xFF212121));
      expect(StPalette.dark.native, const Color(0xFFF2D06B));
    });

    test('text tokens meet WCAG AA (4.5:1) on the page, cards and sheets in both themes', () {
      for (final p in [StPalette.light, StPalette.dark]) {
        for (final bg in [p.bg, p.surface, p.sheet]) {
          for (final (name, fg) in [
            ('text', p.text),
            ('text2', p.text2),
            ('muted', p.muted),
            ('native', p.native),
            ('accent', p.accent),
            ('danger', p.danger),
          ]) {
            expect(contrastRatio(fg, bg), greaterThanOrEqualTo(4.5), reason: '${p.brightness.name} $name on $bg');
          }
        }
        expect(contrastRatio(p.primaryInk, p.primaryFill), greaterThanOrEqualTo(4.5));
      }
      // Vietnamese text in light uses a darker gold, not the dark theme's #F2D06B.
      expect(StPalette.light.native, isNot(StColors.gold));
      expect(contrastRatio(StPalette.light.nativeDim, StPalette.light.surface), greaterThanOrEqualTo(4.5));
    });

    test('themes carry their palette; lerp blends between them', () {
      expect(buildTheme(Brightness.light).extension<StPalette>(), same(StPalette.light));
      expect(buildTheme(Brightness.dark).extension<StPalette>(), same(StPalette.dark));
      expect(buildTheme(Brightness.dark), same(buildTheme(Brightness.dark)), reason: 'built once');
      // No shader download on the web (offline it threw an uncaught error on the first tap).
      expect(splashFactoryFor(web: true), same(InkRipple.splashFactory));
      expect(splashFactoryFor(web: false), same(InkSparkle.splashFactory));
      expect(buildTheme(Brightness.light).splashFactory, same(InkSparkle.splashFactory), reason: 'tests run natively');
      final mid = StPalette.light.lerp(StPalette.dark, 0.5);
      expect(mid.bg, Color.lerp(StPalette.light.bg, StPalette.dark.bg, 0.5));
      expect(StPalette.light.lerp(StPalette.dark, 1).text, StPalette.dark.text);
    });
  });

  group('appearance setting', () {
    Future<ProviderContainer> container(Map<String, Object> prefs, FakeRepo repo) async {
      SharedPreferences.setMockInitialValues(prefs);
      final local = LocalStore(await SharedPreferences.getInstance());
      final c = ProviderContainer(overrides: [localStoreProvider.overrideWithValue(local), repositoryProvider.overrideWithValue(repo)]);
      addTearDown(c.dispose);
      return c;
    }

    test('defaults to System', () async {
      final c = await container({}, FakeRepo());
      expect(c.read(themeModeProvider), ThemeMode.system);
    });

    test('reads the saved choice; unknown values fall back to System', () async {
      expect(
        (await container({
          'settings': jsonEncode({'theme_mode': 'light'}),
        }, FakeRepo())).read(themeModeProvider),
        ThemeMode.light,
      );
      expect(
        (await container({
          'settings': jsonEncode({'theme_mode': 'dark'}),
        }, FakeRepo())).read(themeModeProvider),
        ThemeMode.dark,
      );
      expect(
        (await container({
          'settings': jsonEncode({'theme_mode': 'sepia'}),
        }, FakeRepo())).read(themeModeProvider),
        ThemeMode.system,
      );
    });

    test('saves on the device (keeping other settings) and on the account', () async {
      final repo = FakeRepo(syncs: true);
      final c = await container({
        'settings': jsonEncode({'sub_en': false}),
      }, repo);
      await c.read(themeModeProvider.notifier).set(ThemeMode.light);
      expect(c.read(themeModeProvider), ThemeMode.light);
      expect(c.read(localStoreProvider).settings, {'sub_en': false, 'theme_mode': 'light'});
      expect(repo.calls, contains('settings {theme_mode: light}'));
      // Survives a restart.
      c.invalidate(themeModeProvider);
      expect(c.read(themeModeProvider), ThemeMode.light);
    });

    test('offline: the device keeps the choice', () async {
      final c = await container({}, _OfflineSettingsRepo());
      await c.read(themeModeProvider.notifier).set(ThemeMode.dark);
      expect(c.read(themeModeProvider), ThemeMode.dark);
      expect(c.read(localStoreProvider).settings['theme_mode'], 'dark');
    });

    testWidgets('Settings > App > Appearance switches the app between System, Light and Dark', (tester) async {
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      final h = await pumpApp(tester, location: '/settings', now: now, syncs: true, followAppearance: true, prefs: {'onboarded': true});
      Brightness brightness() => Theme.of(tester.element(find.text('Appearance'))).brightness;

      await tester.scrollUntilVisible(find.text('Appearance'), 200);
      await tester.pumpAndSettle();
      expect(find.text('APP'), findsOneWidget);
      expect(find.bySemanticsLabel('System'), findsOneWidget);
      expect(tester.getSemantics(find.bySemanticsLabel('System')), isSemantics(isSelected: true));
      expect(brightness(), Brightness.dark, reason: 'System follows the phone (dark here)');

      await tester.tap(find.text('Light'));
      await tester.pumpAndSettle();
      expect(brightness(), Brightness.light);
      expect(h.container.read(themeModeProvider), ThemeMode.light);
      expect(h.local.settings['theme_mode'], 'light');
      expect(h.repo.calls, contains('settings {theme_mode: light}'));
      expect(tester.getSemantics(find.bySemanticsLabel('Light')), isSemantics(isSelected: true));
      expect(lowContrastText(tester), isEmpty);

      await tester.tap(find.text('Dark'));
      await tester.pumpAndSettle();
      expect(brightness(), Brightness.dark);

      // System follows the phone again.
      await tester.tap(find.text('System'));
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      await tester.pumpAndSettle();
      expect(brightness(), Brightness.light);
      expect(h.local.settings['theme_mode'], 'system');
    });
  });

  group('screens build in both themes with readable text', () {
    for (final light in [true, false]) {
      final mode = light ? 'light' : 'dark';
      final words = [word('commute'), word('grind', savedAt: now.subtract(const Duration(days: 1)))];

      for (final location in ['/profile', '/settings', '/saved', '/history', '/words', '/streak', '/flashcards']) {
        testWidgets('$location ($mode)', (tester) async {
          await pumpApp(
            tester,
            location: location,
            now: now,
            light: light,
            words: words,
            repo: _listsRepo(now),
            prefs: {
              'onboarded': true,
              'streak': jsonEncode({
                'days': ['2026-12-17', '2026-12-18'],
              }),
            },
          );
          expect(tester.takeException(), isNull);
          expect(Theme.of(tester.element(find.byType(Scaffold).last)).brightness, light ? Brightness.light : Brightness.dark);
          expect(lowContrastText(tester), isEmpty);
        });
      }

      testWidgets('word sheet and saved word sheet ($mode)', (tester) async {
        await pumpApp(tester, location: '/words', now: now, light: light, words: words, repo: _LookupRepo(), prefs: {'onboarded': true});
        final ctx = tester.element(find.byType(Scaffold).last);
        showModalBottomSheet<void>(
          context: ctx,
          isScrollControlled: true,
          builder: (_) => const WordSheet(word: 'commute', sentence: 'My daily commute costs more than my lunch.', videoId: 'v1', at: 12),
        );
        await tester.pumpAndSettle();
        expect(find.text('Save word'), findsOneWidget);
        expect(lowContrastText(tester), isEmpty);
        Navigator.of(ctx).pop();
        await tester.pumpAndSettle();

        showModalBottomSheet<void>(
          context: ctx,
          isScrollControlled: true,
          builder: (_) => WordDetailSheet(word: words.first),
        );
        await tester.pumpAndSettle();
        expect(find.text('TIẾNG VIỆT'), findsOneWidget);
        expect(lowContrastText(tester), isEmpty);
      });

      testWidgets('Premium screen ($mode)', (tester) async {
        await pumpApp(tester, location: '/profile', now: now, light: light, prefs: {'onboarded': true});
        showPremium(tester.element(find.byType(Scaffold).last), feature: 'AI explain');
        await tester.pumpAndSettle();
        expect(find.text('Understand every word you hear'), findsOneWidget);
        expect(lowContrastText(tester), isEmpty);
      });

      final brightness = light ? Brightness.light : Brightness.dark;
      testWidgets('channel page ($mode)', (tester) async {
        await tester.runAsync(loadFonts);
        await pump(tester, '/channel/$cityId', ChannelRepo(), brightness: brightness);
        expect(find.text('City Diaries'), findsWidgets);
        expect(lowContrastText(tester), isEmpty);
        await tester.tap(find.text('Clips'));
        await tester.pumpAndSettle();
        expect(lowContrastText(tester), isEmpty);
      });

      testWidgets('search: start page and results ($mode)', (tester) async {
        await tester.runAsync(loadFonts);
        final repo = ScreensRepo()
          ..onSearch = (q, f, topic, cur) => SearchResult(
            videos: [
              card('aaaaaaaaaaa', title: 'A walk in Hanoi'),
              card('bbbbbbbbbbb', title: 'How to study'),
            ],
            channels: const [ChannelSummary(id: cityId, title: 'City Diaries', thumbnailUrl: '', videoCount: 12, levelMin: 4, levelMax: 6)],
            spokenMatches: const {'bbbbbbbbbbb'},
          );
        await pump(tester, '/search', repo, brightness: brightness);
        expect(find.text('Browse topics'), findsOneWidget);
        expect(lowContrastText(tester), isEmpty);
        await tester.enterText(find.byType(TextField), 'walk');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        expect(find.text('A walk in Hanoi'), findsOneWidget);
        expect(lowContrastText(tester), isEmpty);
      });

      testWidgets('notifications ($mode)', (tester) async {
        await tester.runAsync(loadFonts);
        final repo = ScreensRepo()
          ..inbox = [
            inboxItem('n1', at: DateTime.now().subtract(const Duration(hours: 1))),
            inboxItem('n2', read: true, at: DateTime.now().subtract(const Duration(days: 3))),
          ]
          ..unread = 1;
        await pump(tester, '/notifications', repo, brightness: brightness);
        expect(tester.takeException(), isNull);
        expect(lowContrastText(tester), isEmpty);
      });

      testWidgets('free limit sheets ($mode)', (tester) async {
        await pumpApp(tester, location: '/words', now: now, light: light, words: words, prefs: {'onboarded': true});
        final ctx = tester.element(find.byType(Scaffold).last);
        showWordLimitSheet(ctx);
        await tester.pumpAndSettle();
        expect(find.text('Your word list is full'), findsOneWidget);
        expect(lowContrastText(tester), isEmpty);
        Navigator.of(ctx, rootNavigator: true).pop(); // app sheets open on the root navigator
        await tester.pumpAndSettle();

        showModalBottomSheet<void>(
          context: ctx,
          isScrollControlled: true,
          builder: (c) => FreeLimitSheet(
            icon: Icons.headphones_rounded,
            title: 'That’s 5 dictation sentences today. Nice work!',
            body: 'Come back tomorrow for 5 more, or keep going now with Premium.',
            used: 5,
            limit: 5,
            options: [
              LimitOption(
                icon: Icons.workspace_premium_outlined,
                title: 'Try Premium free for 7 days',
                subtitle: 'Unlimited dictation',
                primary: true,
                onTap: () {},
              ),
              LimitOption(icon: Icons.style_outlined, iconColor: c.pal.accent, title: 'Review your words instead', subtitle: '2 saved words', onTap: () {}),
            ],
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Try Premium free for 7 days'), findsOneWidget);
        expect(lowContrastText(tester), isEmpty);
      });
    }

    testWidgets('the tab bar under Clips stays dark in light mode', (tester) async {
      await pumpApp(tester, location: '/clips', now: now, light: true, prefs: {'onboarded': true});
      final label = tester.widget<Text>(find.text('Clips'));
      expect(label.style?.color, StPalette.dark.text);
      await tester.tap(find.text('Home'));
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(find.text('Home')).style?.color, StPalette.light.text);
    });
  });
}

class _LookupRepo extends FakeRepo {
  @override
  Future<DictEntry> lookup(String word, String lang, {bool audioOnly = false}) async => DictEntry(
    lemma: 'commute',
    ipaUs: '/kəˈmjuːt/',
    ipaUk: '',
    pos: 'noun',
    meaning: 'quãng đường đi làm hằng ngày',
    definition: 'Chuyến đi đều đặn giữa nhà và nơi làm việc.',
    tip: 'Nhấn âm 2: com-MUTE',
  );

  @override
  Future<ExplainQuota> explainQuota() async => const ExplainQuota(premium: false, freeLimit: 5, freeUsed: 0);
}

/// Saved videos and watch history to list.
ProfileRepo _listsRepo(DateTime now) {
  VideoCard v(String id, String title) => VideoCard(
    id: id,
    title: title,
    thumbnailUrl: '',
    durationSec: 768,
    publishedAt: DateTime.utc(2026, 12, 1),
    level: 5,
    topicIds: const [4],
    channel: const ChannelRef(id: 'UCcitycitycitycitycityci', title: 'City Diaries', thumbnailUrl: ''),
  );
  return ProfileRepo(syncs: false)
    ..serverSaved = [ListedVideo(v('ccccccccccc', 'Ordering coffee in London'), now)]
    ..history = [ListedVideo(v('ddddddddddd', 'A day in Hanoi'), now.subtract(const Duration(days: 1)))];
}

class _OfflineSettingsRepo extends FakeRepo {
  @override
  Future<void> updateSettings(Map<String, Object?> patch) async => throw offlineError();
}
