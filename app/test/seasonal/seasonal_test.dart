import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PictureRecorder;

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/features/share/share_card.dart';
import 'package:solo_tube/core/platform/browser_host.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/features/seasonal/seasonal_controller.dart';
import 'package:solo_tube/models/community_models.dart';
import 'package:solo_tube/features/seasonal/seasonal_effects.dart';
import 'package:solo_tube/features/seasonal/seasonal_home.dart';
import 'package:solo_tube/features/seasonal/seasonal_playlist_screen.dart';
import 'package:solo_tube/data/repository.dart' show NotFoundException;
import 'package:solo_tube/models/models.dart' show VideoCard;
import 'package:go_router/go_router.dart';
import 'package:solo_tube/features/home/home_screen.dart';
import 'package:solo_tube/features/notifications/notifications_screen.dart';
import 'package:solo_tube/theme/app_theme.dart';
import 'package:solo_tube/theme/colors.dart';
import 'package:solo_tube/theme/seasonal.dart';
import 'package:solo_tube/theme/seasonal_art.dart';

import '../discover/fakes.dart' show card;
import '../support/contrast.dart';
import '../support/fake_browser.dart';
import '../support/fakes.dart';
import '../support/harness.dart' show loadFonts;

/// Windows as the server computes them (Asia/Ho_Chi_Minh, UTC+7).
DateTime ict(int y, int m, int d, [int h = 0]) => DateTime.utc(y, m, d, h).subtract(const Duration(hours: 7));

Map<String, Object?> packJson(String id, DateTime start, DateTime end, {bool? effects, Map<String, Object?>? playlist, Map<String, Object?>? dark}) => {
  'id': id,
  'starts_at': start.toIso8601String(),
  'ends_at': end.toIso8601String(),
  'effects': ?effects,
  'playlist': ?playlist,
  'dark': ?dark,
};

/// The schedule `stctl theme export-static -from 2026-12-01` writes (abridged).
final schedule = [
  SeasonalPack.fromJson(packJson('noel', ict(2026, 12, 15), ict(2026, 12, 27)))!,
  SeasonalPack.fromJson(packJson('new_year', ict(2026, 12, 27), ict(2027, 1, 5)))!,
  SeasonalPack.fromJson(packJson('tet', ict(2027, 1, 30), ict(2027, 2, 14)))!,
  SeasonalPack.fromJson(packJson('trung_thu', ict(2027, 9, 5), ict(2027, 9, 19)))!,
  SeasonalPack.fromJson(packJson('halloween', ict(2027, 10, 24), ict(2027, 11, 2)))!,
];

class FakeSource implements SeasonalSource {
  FakeSource(this.next);
  SeasonalFetch Function() next;
  final etags = <String?>[];
  int calls = 0;
  @override
  Future<SeasonalFetch> fetch({String? etag}) async {
    calls++;
    etags.add(etag);
    return next();
  }
}

Future<ProviderContainer> seasonContainer({
  required DateTime now,
  SeasonalSource? source,
  Map<String, Object> prefs = const {},
  String? preview,
  DateTime Function()? clock,
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  final local = LocalStore(await SharedPreferences.getInstance());
  final c = ProviderContainer(
    overrides: [
      localStoreProvider.overrideWithValue(local),
      repositoryProvider.overrideWithValue(FakeRepo()),
      seasonalClockProvider.overrideWithValue(clock ?? () => now),
      seasonalSourceProvider.overrideWithValue(source ?? FakeSource(() => const SeasonalFetch())),
      seasonalPreviewProvider.overrideWithValue(preview),
    ],
  );
  addTearDown(c.dispose);
  return c;
}

Future<void> settle() => Future<void>.delayed(Duration.zero).then((_) => Future<void>.delayed(Duration.zero));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('resolution by date', () {
    test('each pack is active inside its window only', () {
      expect(resolveSeasonalPack(schedule, ict(2026, 12, 14, 23))?.id, isNull);
      expect(resolveSeasonalPack(schedule, ict(2026, 12, 15))?.id, 'noel');
      expect(resolveSeasonalPack(schedule, ict(2026, 12, 26, 23))?.id, 'noel');
      expect(resolveSeasonalPack(schedule, ict(2026, 12, 27))?.id, 'new_year', reason: 'end is exclusive; New Year starts on the 27th');
      expect(resolveSeasonalPack(schedule, ict(2027, 1, 1))?.id, 'new_year');
      expect(resolveSeasonalPack(schedule, ict(2027, 1, 10))?.id, isNull);
      expect(resolveSeasonalPack(schedule, ict(2027, 2, 6))?.id, 'tet', reason: 'Tết Đinh Mùi is Feb 6, 2027');
      expect(resolveSeasonalPack(schedule, ict(2027, 2, 14))?.id, isNull);
      expect(resolveSeasonalPack(schedule, ict(2027, 9, 15))?.id, 'trung_thu', reason: 'Trung thu 2027 is Sep 15');
      expect(resolveSeasonalPack(schedule, ict(2027, 10, 31))?.id, 'halloween');
      expect(resolveSeasonalPack(schedule, ict(2027, 11, 2))?.id, isNull);
    });

    test('Vietnam time decides, not the device zone', () {
      // 23:30 UTC on Dec 14 is 06:30 on Dec 15 in Vietnam: Noel has started.
      expect(resolveSeasonalPack(schedule, DateTime.utc(2026, 12, 14, 23, 30))?.id, 'noel');
      expect(resolveSeasonalPack(schedule, DateTime.utc(2026, 12, 14, 16, 59))?.id, isNull);
    });

    test('overlapping windows: the earlier start wins', () {
      final forced = SeasonalPack.fromJson(packJson('tet', ict(2026, 12, 10), ict(2026, 12, 20)))!;
      expect(resolveSeasonalPack([schedule.first, forced], ict(2026, 12, 18))?.id, 'tet');
    });

    test('fromJson rejects unknown packs and bad windows; colors and playlist come through', () {
      expect(SeasonalPack.fromJson(packJson('easter', ict(2026, 1, 1), ict(2026, 1, 2))), isNull);
      expect(SeasonalPack.fromJson({'id': 'tet'}), isNull);
      expect(SeasonalPack.fromJson(packJson('tet', ict(2026, 1, 2), ict(2026, 1, 1))), isNull);
      expect(SeasonalPack.fromJson('tet'), isNull);
      final p = SeasonalPack.fromJson(
        packJson('tet', ict(2027, 1, 30), ict(2027, 2, 14), effects: false, playlist: {'title': 'Tết playlist', 'count': 12}, dark: {'accent': '#ABCDEF'}),
      )!;
      expect(p.effectsAllowed, isFalse);
      expect(p.hasPlaylist, isTrue);
      expect(p.videoCount, 12);
      expect(p.dark.accent, const Color(0xFFABCDEF));
      expect(p.dark.bannerTitle, SeasonalCatalog.builtIn('tet')!.dark.bannerTitle, reason: 'colors not sent keep the built-in ones');
      final back = SeasonalPack.fromJson(jsonDecode(jsonEncode(p.toJson())), effectsAllowed: true)!;
      expect(back.toJson(), p.toJson());
    });

    test('a pack without playlist videos shows no playlist row', () {
      expect(schedule.first.hasPlaylist, isFalse);
    });
  });

  group('static preview data', () {
    test('theme.json lists every pack, each parses and the windows do not overlap', () {
      final j = jsonDecode(File('../deploy/web-preview/data/theme.json').readAsStringSync()) as Map;
      final packs = [for (final p in j['packs'] as List) SeasonalPack.fromJson(p)];
      expect(packs, everyElement(isNotNull));
      expect({for (final p in packs) p!.id}, SeasonalIds.all.toSet());
      for (var i = 1; i < packs.length; i++) {
        expect(packs[i]!.startsAt.isBefore(packs[i - 1]!.endsAt), isFalse, reason: '${packs[i]!.id} overlaps ${packs[i - 1]!.id}');
      }
      expect(packs.where((p) => p!.hasPlaylist), isNotEmpty);
      expect(packs.every((p) => !p!.hasPlaylist || p.playlistSample), isTrue, reason: 'the preview playlist is labelled a sample');
    });

    test('channel_vote.json is a read-only sample', () {
      final j = jsonDecode(File('../deploy/web-preview/data/channel_vote.json').readAsStringSync()) as Map<String, dynamic>;
      final b = ChannelVoteBoard.fromJson(j, readOnly: true);
      expect(b.readOnly, isTrue);
      expect(b.canVote, isFalse);
      expect(b.candidates, isNotEmpty);
      expect(b.winners, isNotEmpty);
    });
  });

  group('colors', () {
    test('every built-in pack meets WCAG AA in dark and light', () {
      for (final id in SeasonalIds.all) {
        final pack = SeasonalCatalog.builtIn(id)!;
        for (final (b, c, pal) in [(Brightness.dark, pack.dark, StPalette.dark), (Brightness.light, pack.light, StPalette.light)]) {
          final why = '$id ${b.name}';
          for (final bg in [c.bannerFrom, c.bannerTo]) {
            expect(contrastRatio(c.bannerTitle, bg), greaterThanOrEqualTo(4.5), reason: '$why title');
            expect(contrastRatio(c.bannerBody, bg), greaterThanOrEqualTo(4.5), reason: '$why body');
          }
          // The badge holds an emblem, not text: a graphic needs 3:1 (WCAG 1.4.11).
          expect(contrastRatio(c.badgeInk, c.badgeFill), greaterThanOrEqualTo(3), reason: '$why badge');
          for (final bg in [pal.bg, pal.surface]) {
            expect(contrastRatio(c.accent, bg), greaterThanOrEqualTo(4.5), reason: '$why accent on page');
          }
        }
      }
    });

    test('share card theme: the pack look in a season, both brightnesses', () {
      final pack = SeasonalCatalog.builtIn('tet')!;
      for (final b in Brightness.values) {
        final t = ShareCardTheme.seasonal(pack, b);
        final bg = (t.background as LinearGradient).colors;
        expect(bg, hasLength(2));
        expect(t.decoration, isNotNull);
        expect(t.badge, isNull);
        for (final c in bg) {
          expect(contrastRatio(t.accent, c), greaterThanOrEqualTo(4.5), reason: '$b accent');
          expect(contrastRatio(t.text, c), greaterThanOrEqualTo(4.5), reason: '$b text');
        }
      }
    });
  });

  group('SeasonalThemeNotifier', () {
    final now = ict(2026, 12, 18, 9);

    test('fetches, caches on the device and revalidates with the ETag', () async {
      final src = FakeSource(() => SeasonalFetch(packs: [schedule.first], etag: '"t1"'));
      final c = await seasonContainer(now: now, source: src);
      c.listen(activeSeasonProvider, (_, _) {});
      expect(c.read(activeSeasonProvider), isNull, reason: 'nothing cached yet');
      await settle();
      expect(c.read(activeSeasonProvider)?.id, 'noel');
      expect(src.etags, [null]);
      final cache = c.read(localStoreProvider).settings[SeasonalThemeNotifier.cacheKey] as Map;
      expect(cache['etag'], '"t1"');

      src.next = () => const SeasonalFetch(notModified: true, etag: '"t1"');
      await c.read(seasonalThemeProvider.notifier).refresh();
      expect(src.etags.last, '"t1"');
      expect(c.read(activeSeasonProvider)?.id, 'noel', reason: '304 keeps the pack');
    });

    test('the cached pack shows at once on the next start, and survives a failed fetch', () async {
      final cached = {
        'packs': [schedule.first.toJson()],
        'etag': '"t1"',
        'fetched_at': now.toIso8601String(),
      };
      final src = FakeSource(() => throw offlineError());
      final c = await seasonContainer(
        now: now,
        source: src,
        prefs: {
          'settings': jsonEncode({SeasonalThemeNotifier.cacheKey: cached}),
        },
      );
      c.listen(activeSeasonProvider, (_, _) {});
      expect(c.read(activeSeasonProvider)?.id, 'noel');
      await settle();
      expect(src.calls, 1);
      expect(c.read(activeSeasonProvider)?.id, 'noel');
    });

    test('a cached pack outside its window is not shown', () async {
      final cached = {
        'packs': [schedule[2].toJson()], // Tết, months away
        'fetched_at': now.toIso8601String(),
      };
      final c = await seasonContainer(
        now: now,
        source: FakeSource(() => throw offlineError()),
        prefs: {
          'settings': jsonEncode({SeasonalThemeNotifier.cacheKey: cached}),
        },
      );
      expect(c.read(activeSeasonProvider), isNull);
    });

    test('remote kill switch: an empty answer removes the cached pack', () async {
      final cached = {
        'packs': [schedule.first.toJson()],
        'etag': '"t1"',
        'fetched_at': now.toIso8601String(),
      };
      final c = await seasonContainer(
        now: now,
        source: FakeSource(() => const SeasonalFetch(etag: '"t0"')),
        prefs: {
          'settings': jsonEncode({SeasonalThemeNotifier.cacheKey: cached}),
        },
      );
      c.listen(activeSeasonProvider, (_, _) {});
      expect(c.read(activeSeasonProvider)?.id, 'noel');
      await settle();
      expect(c.read(activeSeasonProvider), isNull);
      expect(((c.read(localStoreProvider).settings[SeasonalThemeNotifier.cacheKey] as Map)['packs'] as List), isEmpty);
    });

    // Review #21: a pack switched off on the server leaves running apps within the
    // server's refresh interval, and apps coming back after 15 minutes ask again.
    test('while a pack shows, the app asks again every refresh_sec and on resume after 15 minutes', () {
      fakeAsync((async) {
        var clock = now;
        final src = FakeSource(() => SeasonalFetch(packs: [schedule.first], etag: '"t1"', refresh: const Duration(minutes: 30)));
        late ProviderContainer c;
        seasonContainer(now: now, source: src, clock: () => clock).then((v) => c = v);
        async.flushMicrotasks();
        c.listen(activeSeasonProvider, (_, _) {});
        async.flushMicrotasks();
        expect(src.calls, 1);
        expect(c.read(activeSeasonProvider)?.id, 'noel');

        // The server switches the pack off; the running app learns within 30 minutes.
        src.next = () => const SeasonalFetch(etag: '"t0"', refresh: Duration(hours: 6));
        clock = clock.add(const Duration(minutes: 30));
        async.elapse(const Duration(minutes: 30, seconds: 1));
        expect(src.calls, 2);
        expect(c.read(activeSeasonProvider), isNull);
        // Nothing shows now: no more polling.
        async.elapse(const Duration(hours: 2));
        expect(src.calls, 2);

        // Resume: after 15 minutes the app asks again, even with a 6-hour refresh.
        final n = c.read(seasonalThemeProvider.notifier);
        clock = clock.add(const Duration(minutes: 10));
        n.resumed();
        async.flushMicrotasks();
        expect(src.calls, 2, reason: 'fresh enough');
        clock = clock.add(const Duration(minutes: 6));
        n.resumed();
        async.flushMicrotasks();
        expect(src.calls, 3);
      });
    });

    test('the pack changes when a window closes and the next one opens, while the app is open', () {
      fakeAsync((async) {
        var clock = ict(2026, 12, 26, 23);
        late ProviderContainer c;
        seasonContainer(now: clock, source: FakeSource(() => SeasonalFetch(packs: schedule)), clock: () => clock).then((v) => c = v);
        async.flushMicrotasks();
        final seen = <String?>[];
        c.listen(activeSeasonProvider, (_, next) => seen.add(next?.id), fireImmediately: true);
        async.flushMicrotasks();
        expect(c.read(activeSeasonProvider)?.id, 'noel');
        // Midnight: Noël ends, New Year starts (the boundary timer, 1 s after).
        clock = clock.add(const Duration(hours: 1, seconds: 1));
        async.elapse(const Duration(hours: 1, seconds: 1));
        expect(c.read(activeSeasonProvider)?.id, 'new_year');
        expect(seen.last, 'new_year');
        expect(c.read(seasonalThemeProvider).tick, 1);
      });
    });

    test('refresh(ifOlderThan) skips a fresh config', () async {
      final src = FakeSource(() => SeasonalFetch(packs: [schedule.first], etag: '"t1"'));
      final c = await seasonContainer(now: now, source: src);
      c.listen(activeSeasonProvider, (_, _) {});
      await settle();
      await c.read(seasonalThemeProvider.notifier).refresh(ifOlderThan: const Duration(hours: 6));
      expect(src.calls, 1);
    });
  });

  group('settings and preview', () {
    final now = ict(2026, 12, 18, 9);

    test('Seasonal themes off: no pack, no effects, standard share card', () async {
      final c = await seasonContainer(
        now: now,
        source: FakeSource(() => SeasonalFetch(packs: [schedule.first])),
      );
      c.listen(activeSeasonProvider, (_, _) {});
      await settle();
      expect(c.read(seasonalEffectsOnProvider), isTrue);
      await c.read(seasonalPrefsProvider.notifier).setThemes(false);
      expect(c.read(activeSeasonProvider), isNull);
      expect(c.read(seasonalEffectsOnProvider), isFalse);
      expect(c.read(seasonalShareCardThemeProvider)(Brightness.dark), isNull);
      expect(c.read(localStoreProvider).settings[SeasonalPrefsNotifier.themesKey], false);
    });

    test('in a season the share card takes the pack\'s look', () async {
      final c = await seasonContainer(
        now: now,
        source: FakeSource(() => SeasonalFetch(packs: [schedule.first])),
      );
      c.listen(activeSeasonProvider, (_, _) {});
      await settle();
      final pack = c.read(activeSeasonProvider)!;
      for (final b in Brightness.values) {
        final theme = c.read(seasonalShareCardThemeProvider)(b)!;
        final want = ShareCardTheme.seasonal(pack, b);
        expect(theme.brightness, b);
        expect(theme.background, want.background);
        expect(theme.text, want.text);
        expect(theme.decoration, isNotNull);
      }
    });

    test('Effects off keeps the theme; the server can turn effects off too', () async {
      final c = await seasonContainer(
        now: now,
        source: FakeSource(() => SeasonalFetch(packs: [schedule.first])),
      );
      c.listen(activeSeasonProvider, (_, _) {});
      await settle();
      await c.read(seasonalPrefsProvider.notifier).setEffects(false);
      expect(c.read(activeSeasonProvider)?.id, 'noel');
      expect(c.read(seasonalEffectsOnProvider), isFalse);

      final noFx = SeasonalPack.fromJson(packJson('noel', ict(2026, 12, 15), ict(2026, 12, 27), effects: false))!;
      final c2 = await seasonContainer(
        now: now,
        source: FakeSource(() => SeasonalFetch(packs: [noFx])),
      );
      c2.listen(activeSeasonProvider, (_, _) {});
      await settle();
      expect(c2.read(activeSeasonProvider)?.id, 'noel');
      expect(c2.read(seasonalEffectsOnProvider), isFalse);
    });

    test('the saved settings are read back', () async {
      final c = await seasonContainer(
        now: now,
        prefs: {
          'settings': jsonEncode({SeasonalPrefsNotifier.themesKey: true, SeasonalPrefsNotifier.effectsKey: false}),
        },
      );
      expect(c.read(seasonalPrefsProvider).effects, isFalse);
      expect(c.read(seasonalPrefsProvider).themes, isTrue);
    });

    test('?theme= forces any pack now; ?theme=none hides the current one', () async {
      for (final id in SeasonalIds.all) {
        final c = await seasonContainer(now: now, preview: id);
        expect(c.read(activeSeasonProvider)?.id, id);
        expect(c.read(activeSeasonProvider)!.forced, isTrue);
      }
      final none = await seasonContainer(
        now: now,
        preview: 'none',
        source: FakeSource(() => SeasonalFetch(packs: [schedule.first])),
      );
      none.listen(activeSeasonProvider, (_, _) {});
      await settle();
      expect(none.read(activeSeasonProvider), isNull);
      final bogus = await seasonContainer(now: now, preview: 'easter');
      expect(bogus.read(activeSeasonProvider), isNull);
    });

    test('?theme= for a pack the server lists shows that pack (its colours and playlist), forced now', () async {
      final c = await seasonContainer(now: now, preview: 'tet', source: FakeSource(() => SeasonalFetch(packs: schedule)));
      c.listen(activeSeasonProvider, (_, _) {});
      await settle();
      final pack = c.read(activeSeasonProvider)!;
      expect(pack.id, 'tet');
      expect(pack.forced, isTrue);
      expect(pack.activeAt(now), isTrue);
      expect(pack.name, schedule[2].name);
    });

    test('the preview is read from the web page address, in debug builds only', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      expect(c.read(seasonalPreviewProvider), isNull, reason: 'not on the web');
      useWeb(host: FakeBrowserHost(locationHref: 'https://app.test/home?theme=tet'));
      final web = ProviderContainer();
      addTearDown(web.dispose);
      expect(web.read(seasonalPreviewProvider), 'tet');
      BrowserHost.instance = FakeBrowserHost(locationHref: 'https://app.test/home?theme=');
      final empty = ProviderContainer();
      addTearDown(empty.dispose);
      expect(empty.read(seasonalPreviewProvider), isNull);
    });
  });

  group('Home decoration', () {
    setUpAll(loadFonts);
    Future<ProviderContainer> pumpDecoration(
      WidgetTester tester, {
      bool effects = true,
      bool reduceMotion = false,
      bool light = false,
      String? pack = 'tet',
    }) async {
      SharedPreferences.setMockInitialValues({
        'settings': jsonEncode({SeasonalPrefsNotifier.effectsKey: effects}),
      });
      final local = LocalStore(await SharedPreferences.getInstance());
      final c = ProviderContainer(
        overrides: [
          localStoreProvider.overrideWithValue(local),
          repositoryProvider.overrideWithValue(FakeRepo()),
          seasonalClockProvider.overrideWithValue(() => ict(2026, 12, 18, 9)),
          seasonalSourceProvider.overrideWithValue(FakeSource(() => const SeasonalFetch())),
          seasonalPreviewProvider.overrideWithValue(pack ?? 'none'),
        ],
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            theme: buildTheme(light ? Brightness.light : Brightness.dark),
            home: MediaQuery(
              data: MediaQueryData(size: const Size(390, 844), disableAnimations: reduceMotion),
              child: const Scaffold(
                body: Stack(children: [Positioned.fill(child: SeasonalHomeDecoration())]),
              ),
            ),
          ),
        ),
      );
      return c;
    }

    testWidgets('a pack draws its art and plays its effect once, then stops ticking', (tester) async {
      await pumpDecoration(tester);
      expect(find.byKey(const ValueKey('season-art-tet')), findsOneWidget);
      expect(find.byType(SeasonalEffectLayer), findsOneWidget);
      expect(tester.binding.hasScheduledFrame, isTrue);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 30));
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.binding.hasScheduledFrame, isFalse, reason: 'the ticker stops after its run');
      // Back in the app: another run.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(tester.binding.hasScheduledFrame, isFalse, reason: 'not on leaving');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      expect(tester.binding.hasScheduledFrame, isTrue);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 30));
      await tester.pump(const Duration(milliseconds: 16));
    });

    testWidgets('Effects off: art only', (tester) async {
      await pumpDecoration(tester, effects: false);
      expect(find.byKey(const ValueKey('season-art-tet')), findsOneWidget);
      expect(find.byType(SeasonalEffectLayer), findsNothing);
      await tester.pump();
      await tester.pump();
      expect(tester.binding.hasScheduledFrame, isFalse, reason: 'nothing animates');
    });

    testWidgets('reduce motion: art only', (tester) async {
      await pumpDecoration(tester, reduceMotion: true, light: true);
      expect(find.byKey(const ValueKey('season-art-tet')), findsOneWidget);
      expect(find.byType(SeasonalEffectLayer), findsNothing);
    });

    testWidgets('no season: nothing', (tester) async {
      await pumpDecoration(tester, pack: null);
      expect(find.byType(CustomPaint).evaluate().where((e) => (e.widget as CustomPaint).painter is SeasonalArtPainter), isEmpty);
      expect(find.byType(SeasonalEffectLayer), findsNothing);
    });

    testWidgets('every pack paints in dark and light with every effect', (tester) async {
      for (final light in [false, true]) {
        for (final id in SeasonalIds.all) {
          await pumpDecoration(tester, light: light, pack: id);
          await tester.pump(const Duration(seconds: 3));
          expect(tester.takeException(), isNull, reason: '$id light=$light');
          expect(find.byKey(ValueKey('season-art-$id')), findsOneWidget);
        }
      }
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the header art never draws behind the Notifications bell (every pack, dark and light, any safe area)', (tester) async {
      const box = SeasonalArtPainter.size;
      for (final safeTop in [0.0, 20.0, 47.0, 59.0]) {
        final bell = SeasonalHomeDecoration.bellInArt(safeTop);
        for (final b in Brightness.values) {
          for (final id in SeasonalIds.all) {
            final rec = PictureRecorder();
            SeasonalArtPainter(packId: id, brightness: b, clear: bell).paint(Canvas(rec), box);
            final rgba = await tester.runAsync(() async {
              final img = await rec.endRecording().toImage(box.width.toInt(), box.height.toInt());
              return (await img.toByteData())!;
            });
            var drawn = 0;
            for (var y = 0; y < box.height; y++) {
              for (var x = 0; x < box.width; x++) {
                final a = rgba!.getUint8((y * box.width.toInt() + x) * 4 + 3);
                if (a > 0) drawn++;
                // The 48 px button (icon 26 px + badge) sits on the page, never on art.
                if ((Offset(x + 0.5, y + 0.5) - bell).distance <= 24) {
                  expect(a, 0, reason: '$id $b safeTop=$safeTop: art at ($x,$y) behind the bell');
                }
              }
            }
            expect(drawn, greaterThan(300), reason: '$id still draws its art');
          }
        }
      }
    });

    for (final safeTop in [0.0, 47.0]) {
      testWidgets('the art keeps clear of where Home really puts the bell (safe area $safeTop)', (tester) async {
        SharedPreferences.setMockInitialValues({});
        final local = LocalStore(await SharedPreferences.getInstance());
        final c = ProviderContainer(
          overrides: [
            localStoreProvider.overrideWithValue(local),
            repositoryProvider.overrideWithValue(FakeRepo()),
            seasonalClockProvider.overrideWithValue(() => ict(2026, 12, 18, 9)),
            seasonalSourceProvider.overrideWithValue(FakeSource(() => const SeasonalFetch())),
            seasonalPreviewProvider.overrideWithValue('trung_thu'),
          ],
        );
        addTearDown(c.dispose);
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = FakeViewPadding(top: safeTop);
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: c,
            child: MaterialApp(theme: buildTheme(Brightness.dark), home: const HomeScreen()),
          ),
        );
        await tester.pump();
        final art = find.byKey(const ValueKey('season-art-trung_thu'));
        final painter = tester.widget<CustomPaint>(art).painter! as SeasonalArtPainter;
        final bell = tester.getCenter(find.byType(NotificationBell));
        expect(tester.getTopLeft(art) + painter.clear!, offsetMoreOrLessEquals(bell, epsilon: 1));
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('Settings tiles: Effects is disabled while themes are off or the device reduces motion', (tester) async {
      Future<void> pumpTiles({bool reduceMotion = false}) async {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: await seasonContainer(now: ict(2026, 12, 18)),
            child: MaterialApp(
              theme: buildTheme(Brightness.light),
              home: MediaQuery(
                data: MediaQueryData(disableAnimations: reduceMotion),
                child: const Scaffold(body: SeasonalSettingsTiles()),
              ),
            ),
          ),
        );
      }

      SwitchListTile tile(String title) => tester.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, title));

      await pumpTiles();
      expect(tile('Seasonal themes').value, isTrue);
      expect(tile('Effects').value, isTrue);
      expect(tile('Effects').onChanged, isNotNull);
      await tester.tap(find.text('Seasonal themes'));
      await tester.pump();
      expect(tile('Seasonal themes').value, isFalse);
      expect(tile('Effects').onChanged, isNull);

      await pumpTiles(reduceMotion: true);
      expect(find.text('Off while your device reduces motion'), findsOneWidget);
      expect(tile('Effects').value, isFalse);
      expect(tile('Effects').onChanged, isNull);
    });
  });

  group('playlist screen', () {
    Future<void> pumpPlaylist(
      WidgetTester tester,
      String id, {
      List<SeasonalPack> listed = const [],
      Object? Function()? error,
      List<VideoCard> videos = const [],
      bool light = false,
    }) async {
      final c = await seasonContainer(
        now: ict(2026, 12, 18, 9),
        source: FakeSource(() => SeasonalFetch(packs: listed)),
      );
      final router = GoRouter(
        initialLocation: '/season/$id',
        routes: [
          GoRoute(path: '/home', builder: (_, _) => const Text('route:home')),
          GoRoute(
            path: '/season/:id',
            builder: (_, s) => SeasonalPlaylistScreen(packId: s.pathParameters['id']!),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: ProviderContainer(
            parent: c,
            overrides: [
              seasonalPlaylistProvider.overrideWith((ref, id) async {
                final e = error?.call();
                if (e != null) throw e;
                return videos;
              }),
            ],
          ),
          child: MaterialApp.router(theme: buildTheme(light ? Brightness.light : Brightness.dark), routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();
    }

    for (final light in [false, true]) {
      testWidgets('an unknown season says not found, with a way home (${light ? 'light' : 'dark'})', (tester) async {
        await pumpPlaylist(tester, 'bogus', light: light);
        expect(find.byKey(const ValueKey('season-not-found')), findsOneWidget);
        expect(find.text('Playlist not found'), findsOneWidget);
        expect(find.textContaining('being prepared'), findsNothing);
        expect(tester.takeException(), isNull);
        expect(lowContrastText(tester, min: 4.5), isEmpty);
        await tester.tap(find.text('Go to Home'));
        await tester.pumpAndSettle();
        expect(find.text('route:home'), findsOneWidget);
      });
    }

    testWidgets('the server does not know the season: not found', (tester) async {
      await pumpPlaylist(tester, 'tet', error: () => const NotFoundException());
      expect(find.text('Playlist not found'), findsOneWidget);
    });

    testWidgets('a playlist that could not load offers Try again, which shows its videos', (tester) async {
      Object? failure = Exception('offline');
      await pumpPlaylist(tester, 'tet', error: () => failure, videos: [card('vidtet00001', title: 'Tết at home')]);
      expect(find.text("Can't load this playlist"), findsOneWidget);
      failure = null;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('Tết at home'), findsOneWidget);
    });

    testWidgets('a season that is not on now still says its videos are a sample (static preview)', (tester) async {
      final halloween = SeasonalCatalog.builtIn('halloween')!.copyWith(startsAt: ict(2026, 10, 25), endsAt: ict(2026, 11, 1));
      final sample = SeasonalPack.fromJson({
        ...halloween.toJson(),
        'playlist': {...(halloween.toJson()['playlist'] as Map), 'sample': true},
      })!;
      await pumpPlaylist(tester, 'halloween', listed: [sample]);
      expect(find.textContaining('Preview: these are sample videos'), findsOneWidget);
      expect(find.text('Playlist not found'), findsNothing);
    });
  });
}
