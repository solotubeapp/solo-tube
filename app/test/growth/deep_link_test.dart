import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/core/growth.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/data/repository.dart';
import 'package:solo_tube/features/clips/clips_controller.dart';
import 'package:solo_tube/features/growth/link_screens.dart';
import 'package:solo_tube/models/clip.dart';
import 'package:solo_tube/models/growth.dart';
import 'package:solo_tube/theme/app_theme.dart';

import '../clips/fakes.dart';
import '../support/harness.dart' show loadFonts;
import 'fakes.dart';

/// The clips fake, plus one clip that can be opened by id.
class _ClipRepo extends FakeRepo {
  _ClipRepo(this.byId, {super.pages});
  final Map<String, Clip> byId;
  bool offline = false;

  @override
  Future<Clip> clip(String id) async {
    if (offline) throw Exception('offline');
    return byId[id] ?? (throw const NotFoundException());
  }
}

/// The app's link routes (as in lib/app.dart), with a marker screen for every place
/// a link can lead to.
final _router = Provider<GoRouter>((ref) {
  Widget at(GoRouterState s) => Scaffold(body: Text('route:${s.uri}'));
  return GoRouter(
    initialLocation: '/home',
    redirect: (_, state) {
      rememberInviteFromLink(ref, state.uri);
      return null;
    },
    routes: [
      GoRoute(path: '/home', builder: (_, s) => at(s)),
      GoRoute(path: '/clips', builder: (_, s) => at(s)),
      GoRoute(path: '/watch/:id', builder: (_, s) => at(s)),
      GoRoute(path: '/invite', builder: (_, s) => at(s)),
      GoRoute(path: '/i/:code', redirect: (_, s) => inviteLinkRedirect(s.pathParameters['code']!)),
      GoRoute(
        path: '/s/:id',
        builder: (_, s) => ShortLinkScreen(key: ValueKey(s.pathParameters['id']), id: s.pathParameters['id']!),
      ),
      GoRoute(
        path: '/clip/:id',
        builder: (_, s) => ClipLinkScreen(key: ValueKey(s.pathParameters['id']), id: s.pathParameters['id']!),
      ),
    ],
  );
});

class _App {
  _App(this.container, this.router);
  final ProviderContainer container;
  final GoRouter router;
}

Future<_App> _pump(WidgetTester tester, {FakeGrowth? growth, _ClipRepo? repo}) async {
  await tester.runAsync(loadFonts);
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final local = await LocalStore.open();
  final container = ProviderContainer(
    overrides: [
      localStoreProvider.overrideWithValue(local),
      growthRepositoryProvider.overrideWithValue(growth ?? FakeGrowth()),
      repositoryProvider.overrideWithValue(repo ?? _ClipRepo({})),
    ],
  );
  addTearDown(container.dispose);
  final router = container.read(_router);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(theme: buildTheme(Brightness.dark), routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
  return _App(container, router);
}

Future<void> _open(WidgetTester tester, _App app, String location) async {
  app.router.go(location);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('/i/<code> opens the Invite screen and keeps the code on the device', (tester) async {
    final app = await _pump(tester);
    await _open(tester, app, '/i/minh4k7');
    expect(find.text('route:/invite?code=minh4k7'), findsOneWidget);
    expect(app.container.read(pendingInviteProvider)?.code, 'MINH4K7');
  });

  testWidgets('/invite?code= is remembered too; a malformed code is not', (tester) async {
    final app = await _pump(tester);
    await _open(tester, app, '/invite?code=ab-cd-ef');
    expect(app.container.read(pendingInviteProvider)?.code, 'ABCDEF');
    await _open(tester, app, '/i/%3Cx%3E');
    expect(app.container.read(pendingInviteProvider)?.code, 'ABCDEF', reason: 'a code that cannot be one is ignored');
  });

  testWidgets('/s/<id> asks the server and goes where the link points', (tester) async {
    final growth = FakeGrowth()..links['Ab3dE6gH'] = const ResolvedLink(kind: 'sentence', path: '/watch/vid1?t=42');
    final app = await _pump(tester, growth: growth);
    await _open(tester, app, '/s/Ab3dE6gH');
    expect(find.text('route:/watch/vid1?t=42'), findsOneWidget);
  });

  testWidgets('/s/<id> that does not exist explains and offers Home', (tester) async {
    final app = await _pump(tester);
    await _open(tester, app, '/s/nope1234');
    expect(find.text("This link doesn't work"), findsOneWidget);
    await tester.tap(find.text('Go to Home'));
    await tester.pumpAndSettle();
    expect(find.text('route:/home'), findsOneWidget);
  });

  testWidgets('/s/<id> offline says to check the connection; Try again opens it', (tester) async {
    final growth = FakeGrowth()
      ..links['Ab3dE6gH'] = const ResolvedLink(kind: 'sentence', path: '/watch/vid1?t=42')
      ..resolveOffline = true;
    final app = await _pump(tester, growth: growth);
    await _open(tester, app, '/s/Ab3dE6gH');
    expect(find.text("Couldn't open the link"), findsOneWidget);
    expect(find.text('Check your connection and try again.'), findsOneWidget);
    growth.resolveOffline = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text('route:/watch/vid1?t=42'), findsOneWidget);
  });

  testWidgets('in the static preview a short link says it opens in the app', (tester) async {
    final app = await _pump(tester, growth: FakeGrowth(online: false));
    await _open(tester, app, '/s/Ab3dE6gH');
    expect(find.text('This link opens in the app'), findsOneWidget);
  });

  testWidgets('/clip/<id> puts the clip first in For You and opens Clips', (tester) async {
    final shared = makeClip('shared');
    final repo = _ClipRepo(
      {'shared': shared},
      pages: {
        ClipTab.forYou: [
          ClipPage([makeClip('a'), makeClip('shared'), makeClip('b')], null),
        ],
      },
    );
    final app = await _pump(tester, repo: repo);
    final sub = app.container.listen(clipsFeedProvider(ClipTab.forYou), (_, _) {});
    addTearDown(sub.close);
    await _open(tester, app, '/clip/shared');
    expect(find.text('route:/clips?c=shared'), findsOneWidget);
    await tester.pumpAndSettle();
    final s = app.container.read(clipsFeedProvider(ClipTab.forYou));
    expect(s.items.map((c) => c.id), ['shared', 'a', 'b'], reason: 'the shared clip goes first, once');
    expect(s.index, 0);
    expect(s.focusSeq, greaterThan(0));
  });

  testWidgets('/clip/<id> that is gone explains; offline offers Try again', (tester) async {
    final repo = _ClipRepo({});
    final app = await _pump(tester, repo: repo);
    await _open(tester, app, '/clip/gone');
    expect(find.text("This clip isn't available"), findsOneWidget);

    repo.offline = true;
    await _open(tester, app, '/clip/other');
    expect(find.text("Couldn't open the clip"), findsOneWidget);
    repo
      ..offline = false
      ..byId['other'] = makeClip('other');
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text('route:/clips?c=other'), findsOneWidget);
  });

  group('ClipFeedNotifier.focus', () {
    test('a loaded feed gets the clip at the learner\'s place, without a duplicate', () async {
      SharedPreferences.setMockInitialValues({});
      final local = await LocalStore.open();
      final repo = _ClipRepo(
        {},
        pages: {
          ClipTab.forYou: [
            ClipPage([makeClip('a'), makeClip('b'), makeClip('c')], null),
          ],
        },
      );
      final c = ProviderContainer(overrides: [localStoreProvider.overrideWithValue(local), repositoryProvider.overrideWithValue(repo)]);
      addTearDown(c.dispose);
      final sub = c.listen(clipsFeedProvider(ClipTab.forYou), (_, _) {});
      addTearDown(sub.close);
      await Future<void>.delayed(Duration.zero);
      final n = c.read(clipsFeedProvider(ClipTab.forYou).notifier)..setIndex(1);
      n.focus(makeClip('c'));
      final s = c.read(clipsFeedProvider(ClipTab.forYou));
      expect(s.items.map((x) => x.id), ['a', 'c', 'b']);
      expect(s.index, 1);
      expect(s.focusSeq, 1);
    });
  });
}
