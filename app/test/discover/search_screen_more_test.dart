import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/features/channels/channel_screen.dart';
import 'package:solo_tube/features/search/search_screen.dart';
import 'package:solo_tube/models/discover_models.dart';

import 'fakes.dart';
import 'screens_test.dart' show ScreensRepo, cityId, loadInter, pump;

void main() {
  setUpAll(loadInter);

  Future<void> type(WidgetTester t, String text) async {
    await t.enterText(find.byType(TextField), text);
    await t.pump(const Duration(milliseconds: 300)); // the suggestions' debounce
    await t.pumpAndSettle();
  }

  testWidgets('typing shows suggestions: search the text, or open a channel or video directly', (t) async {
    final repo = ScreensRepo();
    final (_, router) = await pump(t, '/search', repo);
    await type(t, 'ci');
    expect(find.text('Search for “ci”'), findsOneWidget);
    expect(find.text('ci'), findsWidgets);
    // FakeRepo suggests one video named after the query.
    await t.tap(find.descendant(of: find.byType(ListView), matching: find.text('ci')));
    await t.pumpAndSettle();
    expect(find.text('WATCH vci'), findsOneWidget);
    expect(repo.searchCalls, ['ci']);
    router.pop();
    await t.pumpAndSettle();

    await type(t, 'city ');
    await t.tap(find.text('Search for “city”'));
    await t.pumpAndSettle();
    expect(repo.searchCalls.last, 'city');
  });

  testWidgets('a channel suggestion opens the channel', (t) async {
    final repo = ScreensRepo();
    repo.suggestGate = Completer()..complete(const [SearchSuggestion(kind: 'channel', id: cityId, text: 'City Diaries')]);
    await pump(t, '/search', repo);
    await type(t, 'city');
    await t.tap(find.text('City Diaries'));
    await t.pumpAndSettle();
    expect(find.byType(ChannelScreen), findsOneWidget);
  });

  testWidgets('Clear empties the field and the address and keeps the keyboard', (t) async {
    final repo = ScreensRepo()..onSearch = (q, f, topic, cur) => SearchResult(videos: [card('aaaaaaaaaaa', title: 'A walk')]);
    final (_, router) = await pump(t, '/search?q=walk', repo, link: true);
    expect(find.text('A walk'), findsOneWidget);
    await t.tap(find.byTooltip('Clear'));
    await t.pumpAndSettle();
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
    expect(router.state.uri.toString(), '/search');
    expect(find.text('A walk'), findsNothing);
    expect(find.text('Browse topics'), findsOneWidget);
  });

  testWidgets('a failed search offers to try again', (t) async {
    var fail = true;
    final repo = ScreensRepo()
      ..onSearch = (q, f, topic, cur) {
        if (fail) throw Exception('offline');
        return SearchResult(videos: [card('aaaaaaaaaaa', title: 'Back online')]);
      };
    await pump(t, '/search', repo);
    await t.enterText(find.byType(TextField), 'walk');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pumpAndSettle();
    expect(find.text("Can't search right now"), findsOneWidget);
    fail = false;
    await t.tap(find.text('Try again'));
    await t.pumpAndSettle();
    expect(find.text('Back online'), findsOneWidget);
  });

  testWidgets('close matches say that no video has every word', (t) async {
    final repo = ScreensRepo()..onSearch = (q, f, topic, cur) => SearchResult(videos: [card('aaaaaaaaaaa', title: 'Bread basics')], matchedAnyWord: true);
    await pump(t, '/search?q=bread%20zebra', repo, link: true);
    expect(find.text('No video has every word. Showing close matches.'), findsOneWidget);
  });

  testWidgets('scrolling near the end loads the next page', (t) async {
    final repo = ScreensRepo()
      ..onSearch = (q, f, topic, cur) => SearchResult(
        videos: [for (var i = 0; i < 12; i++) card('${cur == null ? 'a' : 'b'}${'$i'.padLeft(10, '0')}', title: '${cur ?? 'first'} $i')],
        nextCursor: cur == null ? 'p2' : null,
      );
    await pump(t, '/search?q=walk', repo, link: true);
    await t.fling(find.byType(ListView).first, const Offset(0, -3000), 3000);
    await t.pumpAndSettle();
    expect(repo.searchCalls, ['walk', 'walk']);
    await t.scrollUntilVisible(find.text('p2 11'), 300, scrollable: find.byType(Scrollable).last);
    expect(find.text('p2 11'), findsOneWidget);
  });

  testWidgets('a search on its way shows a spinner in place of topics; a next page on its way shows one under the results', (t) async {
    final repo = ScreensRepo()..searchGate = Completer();
    await pump(t, '/search', repo);
    await t.enterText(find.byType(TextField), 'walk');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Browse topics'), findsNothing);
    final first = repo.searchGate!;
    repo.searchGate = Completer();
    first.complete(SearchResult(videos: [for (var i = 0; i < 12; i++) card('a${'$i'.padLeft(10, '0')}', title: 'first $i')], nextCursor: 'p2'));
    await t.pump();
    await t.pump();
    expect(find.text('first 0'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await t.fling(find.byType(ListView).first, const Offset(0, -3000), 3000);
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(repo.searchCalls, ['walk', 'walk']);
    await t.scrollUntilVisible(find.byType(CircularProgressIndicator), 300, scrollable: find.byType(Scrollable).last);
    expect(find.byType(CircularProgressIndicator), findsOneWidget, reason: 'the next page is on its way');
    repo.searchGate!.complete(SearchResult(videos: [card('b0000000000', title: 'second 0')]));
    await t.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await t.scrollUntilVisible(find.text('second 0'), 300, scrollable: find.byType(Scrollable).last);
    expect(find.text('second 0'), findsOneWidget);
  });

  testWidgets('recent searches: tap to search again, remove one, clear all', (t) async {
    final repo = ScreensRepo()..onSearch = (q, f, topic, cur) => SearchResult(videos: [card('aaaaaaaaaaa', title: 'Food $q')]);
    final local = await memoryStore({
      'recent_searches': ['street food', 'pho', 'tea'],
    });
    await pump(t, '/search', repo, local: local);
    await t.tap(find.byTooltip('Remove pho'));
    await t.pumpAndSettle();
    expect(local.recentSearches, ['street food', 'tea']);
    await t.tap(find.text('street food'));
    await t.pumpAndSettle();
    expect(find.text('Food street food'), findsOneWidget);

    await t.tap(find.byTooltip('Clear'));
    await t.pumpAndSettle();
    await t.tap(find.text('Clear all'));
    await t.pumpAndSettle();
    expect(local.recentSearches, isEmpty);
    expect(find.text('Recent searches'), findsNothing);
  });

  testWidgets('a topic browses its videos; its chip clears it', (t) async {
    final repo = ScreensRepo()..onSearch = (q, f, topic, cur) => SearchResult(videos: [if (topic != null) card('aaaaaaaaaaa', title: 'Topic $topic video')]);
    await pump(t, '/search', repo);
    await t.tap(find.text('Entertainment'));
    await t.pumpAndSettle();
    expect(find.textContaining('video'), findsWidgets);
    expect(find.byIcon(Icons.close_rounded), findsWidgets);
  });

  testWidgets('Home\'s search bar opens search', (t) async {
    final router = GoRouter(
      initialLocation: '/home',
      routes: [
        GoRoute(path: '/home', builder: (_, _) => const Scaffold(body: HomeSearchBar())),
        GoRoute(path: '/search', builder: (_, _) => const Scaffold(body: Text('SEARCH'))),
      ],
    );
    addTearDown(router.dispose);
    await t.pumpWidget(MaterialApp.router(routerConfig: router));
    await t.tap(find.byKey(const ValueKey('home-search')));
    await t.pumpAndSettle();
    expect(find.text('SEARCH'), findsOneWidget);
  });
}
