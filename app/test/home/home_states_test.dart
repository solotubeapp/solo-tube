import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/core/connectivity.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/data/repository.dart' show FeedTab, FeedTabX;
import 'package:solo_tube/features/home/feed_controller.dart';
import 'package:solo_tube/features/home/home_screen.dart';
import 'package:solo_tube/features/offline/offline_view.dart';
import 'package:solo_tube/features/seasonal/seasonal_controller.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/theme/app_theme.dart';
import 'package:solo_tube/theme/seasonal.dart';

import '../discover/fakes.dart' show card;
import '../support/fakes.dart';
import '../support/harness.dart' show loadFonts;

DioException get _offline => DioException.connectionError(requestOptions: RequestOptions(path: '/v1/feed'), reason: 'Failed host lookup');

/// Feeds answered by [answer] per tab; every call is recorded.
class _HomeRepo extends FakeRepo {
  _HomeRepo(this.answer);
  Object Function(FeedTab tab) answer;
  final feedCalls = <FeedTab>[];
  int continueCalls = 0;
  VideoCard? resume;

  @override
  Future<FeedPage> feed(FeedTab tab, {String? cursor}) async {
    feedCalls.add(tab);
    final a = answer(tab);
    if (a is FeedPage) return a;
    throw a;
  }

  @override
  Future<VideoCard?> continueWatching() async {
    continueCalls++;
    return resume;
  }
}

FeedPage _page([int n = 3]) => FeedPage([for (var i = 0; i < n; i++) card('vid0000000$i', title: 'Video $i')], null);

Future<ProviderContainer> _pump(WidgetTester t, _HomeRepo repo, {
  List<Override> overrides = const [],
  List<SavedWord> words = const [],
  Future<bool> Function()? probe,
}) async {
  await t.runAsync(loadFonts);
  t.view.physicalSize = const Size(390 * 3, 844 * 3);
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  SharedPreferences.setMockInitialValues({});
  final local = LocalStore(await SharedPreferences.getInstance());
  if (words.isNotEmpty) await local.setSavedWords(words);
  final c = ProviderContainer(
    retry: (_, _) => null,
    overrides: [
      localStoreProvider.overrideWithValue(local),
      repositoryProvider.overrideWithValue(repo),
      seasonalPreviewProvider.overrideWithValue('none'),
      networkProbeProvider.overrideWithValue(probe ?? () async => true),
      ...overrides,
    ],
  );
  addTearDown(c.dispose);
  final router = GoRouter(
    routes: [
      GoRoute(path: '/', builder: (_, _) => const HomeScreen()),
      GoRoute(path: '/words', builder: (_, _) => const Text('WORDS')),
      GoRoute(path: '/season/:id', builder: (_, s) => Text('SEASON ${s.pathParameters['id']}')),
      GoRoute(path: '/watch/:id', builder: (_, s) => Text('WATCH ${s.pathParameters['id']}')),
    ],
  );
  addTearDown(router.dispose);
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: c,
      child: MaterialApp.router(theme: buildTheme(Brightness.dark), routerConfig: router),
    ),
  );
  await t.pumpAndSettle();
  return c;
}

void main() {
  testWidgets('offline with nothing loaded: the offline view; back online reloads the failed feeds and Continue', (t) async {
    var online = false;
    final repo = _HomeRepo((_) => online ? _page() : _offline);
    final c = await _pump(t, repo);
    expect(find.byType(OfflineView), findsOneWidget);
    expect(c.read(networkStatusProvider).online, isFalse);
    final feedsBefore = repo.feedCalls.length, continueBefore = repo.continueCalls;
    online = true;
    c.read(networkStatusProvider.notifier).reportOk();
    await t.pumpAndSettle();
    expect(find.text('Video 0'), findsOneWidget);
    expect(repo.feedCalls.length, greaterThan(feedsBefore), reason: 'the failed For You feed is loaded again');
    expect(repo.continueCalls, continueBefore + 1);
  });

  testWidgets('Try again in the offline view reloads once the server answers', (t) async {
    var online = false;
    final repo = _HomeRepo((_) => online ? _page() : _offline);
    await _pump(t, repo);
    online = true;
    await t.tap(find.descendant(of: find.byType(OfflineView), matching: find.text('Try again')));
    await t.pumpAndSettle();
    expect(find.text('Video 0'), findsOneWidget);
  });

  testWidgets('Following with no channels points back to For You', (t) async {
    final repo = _HomeRepo((tab) => tab == FeedTab.following ? const FeedPage([], null) : _page());
    await _pump(t, repo);
    await t.tap(find.text(FeedTab.following.label));
    await t.pumpAndSettle();
    expect(find.text('Follow channels you like'), findsOneWidget);
    await t.tap(find.text('Find videos'));
    await t.pumpAndSettle();
    expect(find.text('Video 0'), findsOneWidget);
    expect(find.text('Follow channels you like'), findsNothing);
  });

  testWidgets('pulling For You down reloads it and Continue', (t) async {
    final repo = _HomeRepo((_) => _page());
    await _pump(t, repo);
    final feeds = repo.feedCalls.where((f) => f == FeedTab.forYou).length, cont = repo.continueCalls;
    await t.fling(find.text('Video 0'), const Offset(0, 500), 1000);
    await t.pumpAndSettle();
    expect(repo.feedCalls.where((f) => f == FeedTab.forYou).length, feeds + 1);
    expect(repo.continueCalls, cont + 1);
  });

  testWidgets('in a season with a playlist, its banner heads For You and opens the playlist', (t) async {
    final tet = SeasonalCatalog.builtIn('tet')!;
    final pack = SeasonalPack(
      id: tet.id,
      name: tet.name,
      startsAt: DateTime(2026),
      endsAt: DateTime(2030),
      effect: tet.effect,
      dark: tet.dark,
      light: tet.light,
      playlistTitle: 'Tết in English',
      playlistCount: 12,
    );
    await _pump(t, _HomeRepo((_) => _page()), overrides: [activeSeasonProvider.overrideWithValue(pack)]);
    expect(find.bySemanticsLabel(RegExp('Tết in English')), findsOneWidget);
    await t.tap(find.bySemanticsLabel(RegExp('Tết in English')));
    await t.pumpAndSettle();
    expect(find.text('SEASON tet'), findsOneWidget);
  });

  testWidgets('a learner between the feed\'s levels is told the cards are the closest there are', (t) async {
    final repo = _HomeRepo((_) => FeedPage([card('vidlow00000', title: 'Easy', level: 1), card('vidhigh0000', title: 'Hard', level: 9.8)], null));
    await _pump(t, repo, overrides: []);
    // Level 5 (B1) by default: one card is easier, one harder, none at the level.
    expect(find.textContaining('These are the closest to'), findsOneWidget);
    expect(find.textContaining('a step or two harder'), findsNothing);
    expect(find.textContaining('a bit easier'), findsNothing);
  });

  group('offline corners', () {
    testWidgets('saved words stay one tap away', (t) async {
      await _pump(t, _HomeRepo((_) => _offline), words: [word('commute')]);
      expect(find.text('Check your connection and try again. Your saved words still work offline.'), findsOneWidget);
      await t.tap(find.text('Review saved words'));
      await t.pumpAndSettle();
      expect(find.text('WORDS'), findsOneWidget);
    });

    testWidgets('Try again shows it is checking and cannot be pressed twice', (t) async {
      final probe = Completer<bool>();
      var probes = 0;
      await _pump(
        t,
        _HomeRepo((_) => _offline),
        probe: () {
          probes++;
          return probe.future;
        },
      );
      final button = find.descendant(of: find.byType(OfflineView), matching: find.byType(FilledButton));
      await t.tap(button);
      await t.pump();
      expect(find.descendant(of: button, matching: find.byType(CircularProgressIndicator)), findsOneWidget);
      expect(t.widget<FilledButton>(button).onPressed, isNull);
      probe.complete(false);
      await t.pumpAndSettle();
      expect(find.descendant(of: button, matching: find.text('Try again')), findsOneWidget);
      expect(probes, 1);
    });

    testWidgets('with the feed loaded, the banner\'s Retry checks, then reloads', (t) async {
      final probe = Completer<bool>();
      final repo = _HomeRepo((_) => _page());
      final c = await _pump(t, repo, probe: () => probe.future);
      c.read(networkStatusProvider.notifier).report(_offline);
      await t.pumpAndSettle();
      expect(find.text('You’re offline. Showing what’s already loaded.'), findsOneWidget);
      expect(find.text('Video 0'), findsOneWidget);
      final retry = find.ancestor(of: find.text('Retry'), matching: find.byType(TextButton));
      final feeds = repo.feedCalls.length;
      await t.tap(retry);
      await t.pump();
      expect(find.descendant(of: find.byType(OfflineBanner), matching: find.byType(CircularProgressIndicator)), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
      probe.complete(true);
      await t.pumpAndSettle();
      expect(find.text('You’re offline. Showing what’s already loaded.'), findsNothing);
      expect(repo.feedCalls.length, feeds + 1);
    });
  });

  testWidgets('a short first page loads the next one, without repeats', (t) async {
    final repo = _PagedHomeRepo();
    final c = await _pump(t, repo);
    expect(repo.cursors, [null, '1']);
    expect(find.text('Video 0'), findsOneWidget);
    expect(find.text('Video 1'), findsOneWidget);
    expect(c.read(feedProvider(FeedTab.forYou)).items.map((v) => v.id), ['vid00000000', 'vid00000001']);
  });

  test('a next page that fails keeps the cards and the way to more', () async {
    final repo = _PagedHomeRepo()..failSecond = true;
    final c = ProviderContainer(overrides: [repositoryProvider.overrideWithValue(repo)]);
    addTearDown(c.dispose);
    c.listen(feedProvider(FeedTab.forYou), (_, _) {});
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    await c.read(feedProvider(FeedTab.forYou).notifier).loadMore();
    final s = c.read(feedProvider(FeedTab.forYou));
    expect(s.items.map((v) => v.id), ['vid00000000']);
    expect(s.error, isNotNull);
    expect(s.hasMore, isTrue);
  });

  testWidgets('a card opens its video', (t) async {
    await _pump(t, _HomeRepo((_) => _page()));
    await t.tap(find.text('Video 1'));
    await t.pumpAndSettle();
    expect(find.text('WATCH vid00000001'), findsOneWidget);
  });

  testWidgets('the Continue watching bar opens the video where it was left', (t) async {
    await _pump(t, _HomeRepo((_) => _page())..resume = card('vidresume00', title: 'Half watched'));
    expect(find.text('Half watched'), findsOneWidget);
    await t.tap(find.text('Half watched'));
    await t.pumpAndSettle();
    expect(find.text('WATCH vidresume00'), findsOneWidget);
  });
}

/// For You in two pages; the second repeats the first card (or fails).
class _PagedHomeRepo extends _HomeRepo {
  _PagedHomeRepo() : super((_) => _page());
  final cursors = <String?>[];
  bool failSecond = false;

  @override
  Future<FeedPage> feed(FeedTab tab, {String? cursor}) async {
    if (tab != FeedTab.forYou) return _page();
    cursors.add(cursor);
    if (cursor == null) return FeedPage([card('vid00000000', title: 'Video 0')], '1');
    if (failSecond) throw _offline;
    return FeedPage([card('vid00000000', title: 'Video 0'), card('vid00000001', title: 'Video 1')], null);
  }
}
