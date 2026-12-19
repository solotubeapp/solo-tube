import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/core/platform/browser_history.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/data/repository.dart';
import 'package:solo_tube/data/static_repository.dart';
import 'package:solo_tube/features/home/home_screen.dart';
import 'package:solo_tube/features/onboarding/topics_screen.dart';
import 'package:solo_tube/features/seasonal/seasonal_controller.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/theme/app_theme.dart';

import '../platform/route_back_trap_test.dart' show FakeHistory;
import '../support/fakes.dart';
import '../support/harness.dart' show loadFonts;

/// "TV Shows" (topic 7) was retired: 9 topics remain, and a choice saved with 7 by an
/// older build loads without it.

/// Records profile updates (the only call these tests make).
class _ProfileRepo extends FakeRepo {
  final updates = <({double? level, List<int>? topics})>[];

  @override
  Future<UserProfile> updateProfile({String? nativeLang, double? level, List<int>? topics, bool onboarded = false}) async {
    updates.add((level: level, topics: topics));
    return UserProfile(id: 'u', isAnonymous: true, nativeLang: 'vi', level: level ?? 5, topics: topics ?? const [], onboarded: onboarded);
  }
}

UserProfile _server(List<int> topics) => UserProfile(id: 'u', isAnonymous: false, nativeLang: 'vi', level: 7, topics: topics, onboarded: true);

Future<LocalStore> _store(Map<String, Object> values) async {
  SharedPreferences.setMockInitialValues(values);
  return LocalStore(await SharedPreferences.getInstance());
}

ProviderContainer _container(LocalStore local, SoloRepository repo) {
  final c = ProviderContainer(
    overrides: [localStoreProvider.overrideWithValue(local), authServiceProvider.overrideWithValue(FakeAuth()), repositoryProvider.overrideWithValue(repo)],
  );
  addTearDown(c.dispose);
  return c;
}

/// A static snapshot exported before the topic was retired.
class _Snapshot implements HttpClientAdapter {
  static Map<String, Object?> _video(String id, String title, Map<String, double> weights) => {
    'id': id,
    'title': title,
    'thumbnail_url': '',
    'duration_sec': 420,
    'published_at': '2026-12-01T10:00:00Z',
    'level': 5,
    'topic_ids': [for (final k in weights.keys) int.parse(k)],
    'topic_weights': weights,
    'popularity': 0.5,
    'channel': {'id': 'UCshowshowshowshowshowsh', 'title': 'Show Talk', 'thumbnail_url': ''},
  };

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    if (!o.uri.path.endsWith('/catalog.json')) return ResponseBody.fromString('not found', 404);
    final catalog = {
      'videos': [
        _video('tvonly00001', 'Late night monologue', {'7': 1.0}),
        _video('tvmixed0001', 'Movie talk show', {'7': 0.6, '8': 0.4}),
        _video('tvmixed0002', 'Talk show recap', {'7': 0.7, '8': 0.3}),
      ],
    };
    return ResponseBody.fromString(
      jsonEncode(catalog),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  group('Topic', () {
    test('9 topics, TV Shows (7) is gone, ids unchanged', () {
      expect(Topic.all, hasLength(9));
      expect([for (final t in Topic.all) t.id], [1, 2, 3, 4, 5, 6, 8, 9, 10]);
      expect(Topic.all.any((t) => t.slug == 'tv' || t.name == 'TV Shows'), isFalse);
      expect(Topic.nameOf(10), 'Entertainment');
      expect(Topic.nameOf(7), '');
      expect(Topic.isActive(7), isFalse);
      expect(Topic.isActive(0), isFalse);
      expect(Topic.isActive(11), isFalse);
      expect(Topic.isActive(8), isTrue);
      expect(Topic.minPicked, 3);
    });

    test('activeOnly drops retired, unknown and repeated ids and keeps the order', () {
      expect(Topic.activeOnly([9, 7, 2, 42, 2, 0, 3]), [9, 2, 3]);
      expect(Topic.activeOnly(const []), isEmpty);
      expect(Topic.activeOnly([7]), isEmpty);
    });

    test('topic icons: one per topic, none for the retired one', () {
      expect(topicIcons.keys.toSet(), {for (final t in Topic.all) t.id});
    });

    test("a video's topic line skips a retired topic", () {
      VideoCard card(List<int> ids) => VideoCard(
        id: 'v',
        title: 't',
        thumbnailUrl: '',
        durationSec: 60,
        publishedAt: null,
        level: 5,
        topicIds: ids,
        channel: const ChannelRef(id: 'c', title: 'c', thumbnailUrl: ''),
      );
      expect(card([7, 8]).topicName, 'Movie Reviews');
      expect(card([2, 7]).topicName, 'Tech & AI');
      expect(card([7]).topicName, '');
      expect(card(const []).topicName, '');
    });
  });

  group('saved topics', () {
    test('LocalStore drops 7 and unreadable entries saved by an older build', () async {
      final local = await _store({
        'topics': ['7', '2', 'x', '3', '9'],
      });
      expect(local.topics, [2, 3, 9]);
      expect((await _store({})).topics, isEmpty);
    });

    test('the profile loads without 7; setTopics never stores it', () async {
      final local = await _store({
        'onboarded': true,
        'topics': ['2', '7', '3', '9'],
      });
      final c = _container(local, _ProfileRepo());
      expect(c.read(profileProvider).topics, [2, 3, 9]);
      await c.read(profileProvider.notifier).setTopics([7, 1, 4, 5]);
      expect(c.read(profileProvider).topics, [1, 4, 5]);
      expect(local.topics, [1, 4, 5]);
    });

    test('sync sends the topics when 3 remain', () async {
      final repo = _ProfileRepo();
      final local = await _store({
        'onboarded': true,
        'topics': ['7', '1', '2', '3'],
      });
      await _container(local, repo).read(profileProvider.notifier).syncToServer();
      expect(repo.updates.single.topics, [1, 2, 3]);
    });

    test('sync leaves the topics out when fewer than 3 remain, so the rest still syncs', () async {
      final repo = _ProfileRepo();
      final local = await _store({
        'onboarded': true,
        'level': 6.5,
        'topics': ['7', '1', '2'],
      });
      await _container(local, repo).read(profileProvider.notifier).syncToServer();
      expect(repo.updates.single.topics, isNull);
      expect(repo.updates.single.level, 6.5);
    });

    test("adopting the account's profile drops 7, and keeps the local topics when fewer than 3 remain", () async {
      final local = await _store({
        'topics': ['4', '5', '6'],
      });
      final c = _container(local, _ProfileRepo());
      final n = c.read(profileProvider.notifier);
      await n.adoptServer(_server([7, 1, 2]));
      expect(c.read(profileProvider).topics, [4, 5, 6]);
      expect(local.topics, [4, 5, 6]);
      expect(c.read(profileProvider).level, 7);
      await n.adoptServer(_server([7, 1, 2, 3]));
      expect(c.read(profileProvider).topics, [1, 2, 3]);
      expect(local.topics, [1, 2, 3]);
    });
  });

  group('asked once to pick again (QA round 6 Android L5)', () {
    test('only an onboarded learner whose saved topics lost a retired one and kept fewer than 3', () async {
      expect((await _store({'onboarded': true, 'topics': ['7']})).shouldAskToRepickTopics, isTrue);
      expect((await _store({'onboarded': true, 'topics': ['7', '1', '2']})).shouldAskToRepickTopics, isTrue);
      expect((await _store({'onboarded': true, 'topics': ['7', '1', '2', '3']})).shouldAskToRepickTopics, isFalse, reason: '3 remain');
      expect((await _store({'onboarded': true, 'topics': ['1', '2']})).shouldAskToRepickTopics, isFalse, reason: 'nothing was retired');
      expect((await _store({'onboarded': true})).shouldAskToRepickTopics, isFalse);
      expect((await _store({'topics': ['7']})).shouldAskToRepickTopics, isFalse, reason: 'still onboarding');
      final asked = await _store({'onboarded': true, 'topics': ['7']});
      await asked.setAskedToRepickTopics();
      expect(asked.shouldAskToRepickTopics, isFalse);
      final saved = await _store({'onboarded': true, 'topics': ['7', '1']});
      await saved.setTopics([1, 2, 3]);
      expect(saved.shouldAskToRepickTopics, isFalse, reason: 'picked again');
    });

    Future<LocalStore> pumpHome(WidgetTester tester, List<String> saved, {LocalStore? store}) async {
      await tester.runAsync(loadFonts);
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final local = store ?? await _store({'onboarded': true, 'topics': saved});
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            localStoreProvider.overrideWithValue(local),
            authServiceProvider.overrideWithValue(FakeAuth()),
            repositoryProvider.overrideWithValue(FakeRepo()),
            seasonalPreviewProvider.overrideWithValue('none'),
          ],
          child: MaterialApp.router(
            theme: buildTheme(Brightness.dark),
            routerConfig: GoRouter(
              routes: [
                GoRoute(path: '/', builder: (_, _) => const HomeScreen()),
                GoRoute(path: '/settings/topics', builder: (_, _) => const Text('Topic picker')),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      return local;
    }

    testWidgets('Pick topics opens the picker; until topics are saved it asks again on the next start (QA round 7 Android M2)', (tester) async {
      final local = await pumpHome(tester, const ['7', '2']);
      final sheet = find.byKey(const ValueKey('topics-repick-sheet'));
      expect(sheet, findsOneWidget);
      expect(find.textContaining('only 1 of your topics is left'), findsOneWidget);
      await tester.tap(find.text('Pick topics'));
      await tester.pumpAndSettle();
      expect(find.text('Topic picker'), findsOneWidget);
      expect(local.shouldAskToRepickTopics, isTrue, reason: 'nothing saved yet');
      // Saved: no more asking.
      await local.setTopics([2, 5, 6]);
      expect(local.shouldAskToRepickTopics, isFalse);
    });

    testWidgets('closed without an answer: not again this run, again on the next start', (tester) async {
      final local = await pumpHome(tester, const ['7']);
      expect(find.byKey(const ValueKey('topics-repick-sheet')), findsOneWidget);
      await tester.tapAt(const Offset(195, 60)); // the dim above the sheet
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('topics-repick-sheet')), findsNothing);
      expect(local.shouldAskToRepickTopics, isTrue);
      // Home again in the same run (another tab and back): no nagging.
      await tester.pumpWidget(const SizedBox());
      await pumpHome(tester, const ['7'], store: local);
      expect(find.byKey(const ValueKey('topics-repick-sheet')), findsNothing);
      // The next start (a new store over the same saved values): asked again.
      await tester.pumpWidget(const SizedBox());
      await pumpHome(tester, const ['7'], store: await LocalStore.open());
      expect(find.byKey(const ValueKey('topics-repick-sheet')), findsOneWidget);
    });

    testWidgets('Not now closes it, for good', (tester) async {
      final local = await pumpHome(tester, const ['7']);
      expect(find.textContaining('none of your topics are left'), findsOneWidget);
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('topics-repick-sheet')), findsNothing);
      expect(find.text('Topic picker'), findsNothing);
      expect(local.shouldAskToRepickTopics, isFalse, reason: 'an answer: never asked again');
    });

    testWidgets('two topics left: says so', (tester) async {
      await pumpHome(tester, const ['7', '2', '3']);
      expect(find.textContaining('only 2 of your topics are left'), findsOneWidget);
    });

    testWidgets('a learner with 3 topics is not asked', (tester) async {
      await pumpHome(tester, const ['1', '2', '3']);
      expect(find.byKey(const ValueKey('topics-repick-sheet')), findsNothing);
    });
  });

  group('topic picker', () {
    Future<_ProfileRepo> pumpPicker(WidgetTester tester, List<String> saved, {bool editing = true}) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final local = await _store({'onboarded': true, 'topics': saved});
      final repo = _ProfileRepo();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            localStoreProvider.overrideWithValue(local),
            authServiceProvider.overrideWithValue(FakeAuth()),
            repositoryProvider.overrideWithValue(repo),
            seasonalPreviewProvider.overrideWithValue('none'),
          ],
          child: MaterialApp.router(
            theme: buildTheme(Brightness.dark),
            routerConfig: GoRouter(
              routes: [
                GoRoute(
                  path: '/',
                  builder: (_, _) => TopicsScreen(editing: editing),
                ),
                GoRoute(path: '/profile', builder: (_, _) => const Text('Profile page')),
              ],
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      return repo;
    }

    testWidgets('onboarding shows the 9 topics, no TV Shows', (tester) async {
      await pumpPicker(tester, const [], editing: false);
      for (final t in Topic.all) {
        await tester.dragUntilVisible(find.text(t.name), find.byType(CustomScrollView), const Offset(0, -80));
        expect(find.text(t.name), findsOneWidget);
      }
      expect(find.text('TV Shows'), findsNothing);
      expect(find.text('Pick at least 3'), findsOneWidget);
    });

    testWidgets('Settings: a choice saved with TV Shows opens with the rest, and needs a third topic to save', (tester) async {
      final repo = await pumpPicker(tester, const ['7', '2', '3']);
      expect(find.text('2 selected'), findsOneWidget);
      expect(find.text('Pick at least 3'), findsOneWidget);
      await tester.tap(find.text('Travel'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('3 selected'), findsOneWidget);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(repo.updates.last.topics, [2, 3, 5]);
      expect(find.text('Profile page'), findsOneWidget);
    });

    group('Back with picks not saved yet (QA round 7 Android M2)', () {
      /// Settings > Topics opened from the Profile page, which Back returns to.
      Future<(_ProfileRepo, LocalStore)> pumpFromProfile(WidgetTester tester, List<String> saved, {BrowserHistory? history}) async {
        tester.view.physicalSize = const Size(390 * 3, 844 * 3);
        tester.view.devicePixelRatio = 3;
        addTearDown(tester.view.reset);
        final local = await _store({'onboarded': true, 'topics': saved});
        final repo = _ProfileRepo();
        final router = GoRouter(
          initialLocation: '/profile',
          routes: [
            GoRoute(path: '/profile', builder: (_, _) => const Scaffold(body: Text('Profile page'))),
            GoRoute(path: '/settings/topics', builder: (_, _) => TopicsScreen(editing: true, history: history)),
          ],
        );
        addTearDown(router.dispose);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              localStoreProvider.overrideWithValue(local),
              authServiceProvider.overrideWithValue(FakeAuth()),
              repositoryProvider.overrideWithValue(repo),
              seasonalPreviewProvider.overrideWithValue('none'),
            ],
            child: MaterialApp.router(theme: buildTheme(Brightness.dark), routerConfig: router),
          ),
        );
        router.push('/settings/topics');
        await tester.pumpAndSettle();
        return (repo, local);
      }

      Future<void> pick(WidgetTester tester, List<String> names) async {
        for (final n in names) {
          await tester.tap(find.text(n));
          await tester.pump(const Duration(milliseconds: 300));
        }
      }

      testWidgets('system Back asks; Save keeps them', (tester) async {
        final (repo, local) = await pumpFromProfile(tester, const ['7']);
        await pick(tester, ['Tech & AI', 'Travel', 'Food & Cooking']);
        expect(find.text('3 selected'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('Save your topics?'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('topics-save-on-leave')));
        await tester.pumpAndSettle();
        expect(find.text('Profile page'), findsOneWidget);
        expect(local.topics, [2, 5, 6]);
        expect(repo.updates.last.topics, [2, 5, 6]);
        expect(local.shouldAskToRepickTopics, isFalse);
      });

      testWidgets('the back button asks; Discard leaves them, and Home will ask again', (tester) async {
        final (_, local) = await pumpFromProfile(tester, const ['7']);
        await pick(tester, ['Tech & AI', 'Travel', 'Food & Cooking']);
        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Discard'));
        await tester.pumpAndSettle();
        expect(find.text('Profile page'), findsOneWidget);
        expect(local.topics, isEmpty);
        expect(local.shouldAskToRepickTopics, isTrue);
      });

      testWidgets('closing the question stays on the picker with the picks', (tester) async {
        await pumpFromProfile(tester, const ['7']);
        await pick(tester, ['Tech & AI', 'Travel', 'Food & Cooking']);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await tester.tapAt(const Offset(195, 60));
        await tester.pumpAndSettle();
        expect(find.text('Save your topics?'), findsNothing);
        expect(find.text('3 selected'), findsOneWidget);
      });

      testWidgets('fewer than 3 picked, or nothing changed: Back leaves without asking', (tester) async {
        await pumpFromProfile(tester, const ['7']);
        await pick(tester, ['Tech & AI', 'Travel']);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('Save your topics?'), findsNothing);
        expect(find.text('Profile page'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        await pumpFromProfile(tester, const ['1', '2', '3']);
        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        expect(find.text('Save your topics?'), findsNothing);
        expect(find.text('Profile page'), findsOneWidget);
      });

      testWidgets('web: the browser\'s Back asks too', (tester) async {
        final h = FakeHistory()
          ..entries = 2
          ..index = 1; // /profile, /settings/topics
        final (_, local) = await pumpFromProfile(tester, const ['7'], history: h);
        expect(h.index, 1, reason: 'nothing picked: Back leaves as usual');
        await pick(tester, ['Tech & AI', 'Travel', 'Food & Cooking']);
        expect(h.index, 2, reason: 'picks to lose arm a Back trap');
        h.pressBack();
        await tester.pumpAndSettle();
        expect(h.routerSaw, isEmpty);
        expect(find.text('Save your topics?'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('topics-save-on-leave')));
        // The fake history doesn't drive the router, so the page stays, busy.
        await tester.pump(const Duration(seconds: 1));
        expect(local.topics, [2, 5, 6]);
        expect(h.routerSaw, [0], reason: 'the trap\'s entry went first, then the page');
        await tester.pumpWidget(const SizedBox());
        expect(h.listener, isNull, reason: 'no trap left behind');
      });

      testWidgets("web: unpicking back to under 3 lets the browser's Back leave again", (tester) async {
        final h = FakeHistory()
          ..entries = 2
          ..index = 1;
        await pumpFromProfile(tester, const ['7'], history: h);
        await pick(tester, ['Tech & AI', 'Travel', 'Food & Cooking']);
        expect(h.index, 2);
        await pick(tester, ['Travel']);
        expect(find.text('2 selected'), findsOneWidget);
        expect(h.index, 1, reason: 'nothing to lose: the trap and its extra entry are gone');
        expect(h.routerSaw, isEmpty, reason: 'the trap\'s own Back is not a page change');
        h.pressBack();
        await tester.pumpAndSettle();
        expect(find.text('Save your topics?'), findsNothing);
        expect(h.routerSaw, [0], reason: 'Back goes to the router: the page is left');
      });
    });
  });

  test('a static snapshot tagged with TV Shows: 7 is ignored for topic search and channel topics', () async {
    SharedPreferences.setMockInitialValues({'level': 5.0});
    final local = await LocalStore.open();
    final r = StaticRepository(local, dio: Dio()..httpClientAdapter = _Snapshot(), base: 'http://snapshot', now: () => DateTime.utc(2026, 12, 18, 12));
    expect((await r.search('', topic: 7)).videos, isEmpty);
    expect([for (final v in (await r.search('', topic: 8)).videos) v.id]..sort(), ['tvmixed0001', 'tvmixed0002']);
    final ch = await r.channel('UCshowshowshowshowshowsh');
    expect(ch.topicId, 8, reason: 'the strongest active topic, not tv');
    expect(ch.topicName, 'Movie Reviews');
  });
}
