import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/features/search/search_controller.dart';
import 'package:solo_tube/features/search/text_match.dart';
import 'package:solo_tube/models/discover_models.dart';

import 'fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('text matching', () {
    test('folds case and accents', () {
      expect(foldText('Café Hà Nội'), 'cafe ha noi');
      expect(foldText('ĐƯỜNG Phố'), 'duong pho');
    });

    test('splits on anything that is not a letter or digit', () {
      expect(searchWords("rock'n'roll — 1990s, (live)!"), ['rock', 'n', 'roll', '1990s', 'live']);
      expect(searchWords('  %%% '), isEmpty);
      expect(searchWords('a b c d', max: 2), ['a', 'b']);
    });

    test('prefix matching', () {
      final w = WordSet('Travelling through Vietnam');
      expect(w.hasPrefix('trav'), isTrue);
      expect(w.hasPrefix('vietnam'), isTrue);
      expect(w.hasPrefix('ravel'), isFalse);
      expect(WordSet('').isEmpty, isTrue);
    });
  });

  group('SearchQueryController', () {
    test('typing is debounced into one suggestion request for the latest text', () {
      fakeAsync((async) {
        late FakeRepo repo;
        late SearchQueryController ctrl;
        late SearchState Function() read;
        late ProviderContainer c;
        memoryStore().then((local) {
          repo = FakeRepo();
          c = discoverContainer(local, repo);
          final sub = c.listen(searchControllerProvider, (_, _) {});
          ctrl = c.read(searchControllerProvider.notifier);
          read = sub.read;
        });
        async.flushMicrotasks();

        ctrl.onInput('t');
        async.elapse(const Duration(milliseconds: 100));
        ctrl.onInput('tr');
        async.elapse(const Duration(milliseconds: 100));
        ctrl.onInput('trav');
        async.elapse(const Duration(milliseconds: 249));
        expect(repo.suggestCalls, isEmpty);
        async.elapse(const Duration(milliseconds: 2));
        expect(repo.suggestCalls, ['trav']);
        expect(read().suggestions.single.text, 'trav');

        // Clearing the field drops suggestions without a request.
        ctrl.onInput('  ');
        async.elapse(const Duration(seconds: 1));
        expect(repo.suggestCalls, ['trav']);
        expect(read().suggestions, isEmpty);
        c.dispose();
      });
    });

    test('a late suggestion response for older text is ignored', () async {
      final local = await memoryStore();
      final repo = FakeRepo()..suggestGate = Completer();
      final c = discoverContainer(local, repo);
      addTearDown(c.dispose);
      final sub = c.listen(searchControllerProvider, (_, _) {});
      final ctrl = c.read(searchControllerProvider.notifier);

      ctrl.onInput('city');
      await Future<void>.delayed(SearchQueryController.debounce + const Duration(milliseconds: 20));
      expect(repo.suggestCalls, ['city']);
      ctrl.onInput('city tour'); // the user kept typing; the old answer is stale
      repo.suggestGate!.complete(const [SearchSuggestion(kind: 'video', id: 'x', text: 'City lights')]);
      await Future<void>.delayed(Duration.zero);
      expect(sub.read().suggestions, isEmpty);
    });

    test('responses that arrive after the search screen closed are dropped quietly', () async {
      final local = await memoryStore();
      final repo = FakeRepo()
        ..suggestGate = Completer()
        ..searchGate = Completer();
      final c = discoverContainer(local, repo);
      addTearDown(c.dispose);
      final sub = c.listen(searchControllerProvider, (_, _) {});
      final ctrl = c.read(searchControllerProvider.notifier);

      ctrl.onInput('city');
      await Future<void>.delayed(SearchQueryController.debounce + const Duration(milliseconds: 20));
      final searching = ctrl.submit('city');
      await Future<void>.delayed(Duration.zero);
      expect(repo.searchCalls, ['city']);

      sub.close(); // the learner left search: the auto-dispose controller goes away
      await Future<void>.delayed(Duration.zero);
      repo.suggestGate!.complete(const [SearchSuggestion(kind: 'video', id: 'x', text: 'City lights')]);
      repo.searchGate!.complete(const SearchResult(videos: [], channels: [], nextCursor: null, matchedAnyWord: false));
      await expectLater(searching, completes, reason: 'no "ref used after dispose" error');
      await Future<void>.delayed(Duration.zero);
    });

    test('submitting remembers recent searches: newest first, no duplicates, at most 8', () async {
      final local = await memoryStore();
      final repo = FakeRepo()..onSearch = (q, f, t, c) => SearchResult(videos: [card('vid00000001')]);
      final c = discoverContainer(local, repo);
      addTearDown(c.dispose);
      final sub = c.listen(searchControllerProvider, (_, _) {});
      final ctrl = c.read(searchControllerProvider.notifier);

      for (var i = 1; i <= 9; i++) {
        await ctrl.submit('query $i');
      }
      await ctrl.submit('QUERY 3'); // same search, different case: moves to the top
      final recent = sub.read().recent;
      expect(recent.length, SearchQueryController.maxRecent);
      expect(recent.first, 'QUERY 3');
      expect(recent.where((r) => r.toLowerCase() == 'query 3').length, 1);
      expect(recent, isNot(contains('query 1')));
      expect(local.recentSearches, recent, reason: 'kept on the device');

      await ctrl.removeRecent('query 9');
      expect(local.recentSearches, isNot(contains('query 9')));
      await ctrl.clearRecent();
      expect(sub.read().recent, isEmpty);
      expect(local.recentSearches, isEmpty);
    });

    test('a search that found nothing is not remembered (review #19)', () async {
      final local = await memoryStore();
      final repo = FakeRepo()..onSearch = (q, f, t, c) => q == 'zzzzqq' ? const SearchResult() : SearchResult(videos: [card('vid00000001')]);
      final c = discoverContainer(local, repo);
      addTearDown(c.dispose);
      final sub = c.listen(searchControllerProvider, (_, _) {});
      final ctrl = c.read(searchControllerProvider.notifier);
      await ctrl.submit('cooking');
      await ctrl.submit('zzzzqq');
      expect(sub.read().result!.isEmpty, isTrue);
      expect(sub.read().recent, ['cooking']);
      expect(local.recentSearches, ['cooking']);
    });

    test('recent searches survive a new search screen', () async {
      final local = await memoryStore({
        'recent_searches': ['cooking', 'travel'],
      });
      final c = discoverContainer(local, FakeRepo());
      addTearDown(c.dispose);
      expect(c.read(searchControllerProvider).recent, ['cooking', 'travel']);
    });

    test('blank queries are not searched or remembered', () async {
      final local = await memoryStore();
      final repo = FakeRepo();
      final c = discoverContainer(local, repo);
      addTearDown(c.dispose);
      final sub = c.listen(searchControllerProvider, (_, _) {});
      await c.read(searchControllerProvider.notifier).submit('  ?! ');
      expect(repo.searchCalls, isEmpty);
      expect(sub.read().recent, isEmpty);
      expect(sub.read().idle, isTrue);
    });

    test('filters re-run the search; paging appends without duplicates', () async {
      final local = await memoryStore();
      final repo = FakeRepo();
      final filters = <SearchFilter>[];
      repo.onSearch = (q, f, t, cursor) {
        filters.add(f);
        return cursor == null
            ? SearchResult(videos: [card('aaaaaaaaaaa'), card('bbbbbbbbbbb')], nextCursor: 'p2')
            : SearchResult(videos: [card('bbbbbbbbbbb'), card('ccccccccccc')]);
      };
      final c = discoverContainer(local, repo);
      addTearDown(c.dispose);
      final sub = c.listen(searchControllerProvider, (_, _) {});
      final ctrl = c.read(searchControllerProvider.notifier);

      await ctrl.submit('city');
      expect(sub.read().hasMore, isTrue);
      await ctrl.loadMore();
      expect([for (final v in sub.read().result!.videos) v.id], ['aaaaaaaaaaa', 'bbbbbbbbbbb', 'ccccccccccc']);
      expect(sub.read().hasMore, isFalse);

      await ctrl.setFilter(SearchFilter.myLevel);
      expect(filters.last, SearchFilter.myLevel);
      expect(sub.read().result!.videos.length, 2, reason: 'a new filter starts from the first page');
    });

    test('a slow older search never replaces a newer one', () async {
      final local = await memoryStore();
      final repo = FakeRepo()..searchGate = Completer();
      final c = discoverContainer(local, repo);
      addTearDown(c.dispose);
      final sub = c.listen(searchControllerProvider, (_, _) {});
      final ctrl = c.read(searchControllerProvider.notifier);

      final first = ctrl.submit('old');
      await Future<void>.delayed(Duration.zero);
      final slow = repo.searchGate!;
      repo.searchGate = null;
      repo.onSearch = (q, f, t, cur) => SearchResult(videos: [card('newnewnewne', title: q)]);
      await ctrl.submit('new');
      slow.complete(SearchResult(videos: [card('oldoldoldol', title: 'old')]));
      await first;
      expect(sub.read().result!.videos.single.title, 'new');
    });

    test('browsing a topic without a query searches by topic', () async {
      final local = await memoryStore();
      final repo = FakeRepo();
      int? topicSeen;
      repo.onSearch = (q, f, t, cur) {
        topicSeen = t;
        return SearchResult(videos: [card('aaaaaaaaaaa')]);
      };
      final c = discoverContainer(local, repo);
      addTearDown(c.dispose);
      final sub = c.listen(searchControllerProvider, (_, _) {});
      final ctrl = c.read(searchControllerProvider.notifier);
      await ctrl.browseTopic(4);
      expect(topicSeen, 4);
      expect(sub.read().result!.videos, hasLength(1));
      await ctrl.clearTopic();
      expect(sub.read().idle, isTrue);
    });

    test('clearing the topic of a search with words searches the words alone', () async {
      final local = await memoryStore();
      final repo = FakeRepo();
      final topics = <int?>[];
      repo.onSearch = (q, f, t, cur) {
        topics.add(t);
        return SearchResult(videos: [card('aaaaaaaaaaa')]);
      };
      final c = discoverContainer(local, repo);
      addTearDown(c.dispose);
      final sub = c.listen(searchControllerProvider, (_, _) {});
      final ctrl = c.read(searchControllerProvider.notifier);
      await ctrl.submit('city');
      await ctrl.browseTopic(4);
      expect(sub.read().query, 'city');
      await ctrl.clearTopic();
      expect(topics, [null, 4, null]);
      expect(sub.read().result, isNotNull);
    });

    test('a next page that fails keeps the results and the way to more', () async {
      final local = await memoryStore();
      final repo = FakeRepo();
      repo.onSearch = (q, f, t, cursor) {
        if (cursor != null) throw Exception('offline');
        return SearchResult(videos: [card('aaaaaaaaaaa')], nextCursor: 'p2');
      };
      final c = discoverContainer(local, repo);
      addTearDown(c.dispose);
      final sub = c.listen(searchControllerProvider, (_, _) {});
      final ctrl = c.read(searchControllerProvider.notifier);
      await ctrl.submit('city');
      await ctrl.loadMore();
      expect(sub.read().loadingMore, isFalse);
      expect(sub.read().result!.videos, hasLength(1));
      expect(sub.read().hasMore, isTrue);
    });
  });
}
