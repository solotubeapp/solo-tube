import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/events.dart';
import '../../core/providers.dart';
import '../../models/discover_models.dart';
import 'text_match.dart';

class SearchState {
  const SearchState({
    this.input = '',
    this.query = '',
    this.filter = SearchFilter.all,
    this.topic,
    this.suggestions = const [],
    this.result,
    this.loading = false,
    this.loadingMore = false,
    this.error,
    this.recent = const [],
  });

  /// What is in the text field.
  final String input;

  /// The submitted query the results belong to.
  final String query;
  final SearchFilter filter;

  /// Topic picked from "Browse topics" (filters, or browses when there is no query).
  final int? topic;
  final List<SearchSuggestion> suggestions;
  final SearchResult? result;
  final bool loading, loadingMore;
  final Object? error;
  final List<String> recent;

  /// Nothing searched yet: the screen shows recent searches and topics.
  bool get idle => result == null && !loading && error == null;
  bool get hasMore => result?.nextCursor != null;

  SearchState copyWith({
    String? input,
    String? query,
    SearchFilter? filter,
    int? Function()? topic,
    List<SearchSuggestion>? suggestions,
    SearchResult? Function()? result,
    bool? loading,
    bool? loadingMore,
    Object? Function()? error,
    List<String>? recent,
  }) => SearchState(
    input: input ?? this.input,
    query: query ?? this.query,
    filter: filter ?? this.filter,
    topic: topic != null ? topic() : this.topic,
    suggestions: suggestions ?? this.suggestions,
    result: result != null ? result() : this.result,
    loading: loading ?? this.loading,
    loadingMore: loadingMore ?? this.loadingMore,
    error: error != null ? error() : this.error,
    recent: recent ?? this.recent,
  );
}

/// Search screen logic: debounced typeahead, submitted searches with filters and
/// paging, and recent searches kept on the device.
class SearchQueryController extends Notifier<SearchState> {
  static const debounce = Duration(milliseconds: 250);
  static const maxRecent = 8;

  Timer? _debounce;
  int _seq = 0; // drops responses that arrive after a newer request

  @override
  SearchState build() {
    ref.onDispose(() => _debounce?.cancel());
    return SearchState(recent: ref.read(localStoreProvider).recentSearches);
  }

  /// The text field changed: suggestions follow after a short pause in typing.
  void onInput(String text) {
    _debounce?.cancel();
    state = state.copyWith(input: text);
    if (searchWords(text).isEmpty) {
      state = state.copyWith(suggestions: const []);
      return;
    }
    _debounce = Timer(debounce, () => _suggest(text));
  }

  Future<void> _suggest(String text) async {
    final seq = ++_seq;
    try {
      final s = await ref.read(repositoryProvider).suggest(text);
      if (!ref.mounted) return; // the search screen closed meanwhile
      if (seq == _seq && state.input == text) state = state.copyWith(suggestions: s);
    } catch (_) {
      // Suggestions are a convenience; the search itself still works.
    }
  }

  /// Runs a search for [text] (default: the field) and remembers it if it found anything.
  Future<void> submit([String? text]) async {
    _debounce?.cancel();
    final q = (text ?? state.input).trim();
    if (searchWords(q).isEmpty && state.topic == null) return;
    state = state.copyWith(input: q, query: q, suggestions: const []);
    await _run();
    // Only searches that found something are worth offering again (review #19).
    if (!ref.mounted) return;
    final r = state.result;
    if (q.isNotEmpty && state.query == q && r != null && !r.isEmpty) await _remember(q);
  }

  /// "Browse topics": that topic's videos (with the current query, if any).
  Future<void> browseTopic(int topic) async {
    state = state.copyWith(topic: () => topic, query: state.query.isEmpty ? '' : state.query, suggestions: const []);
    if (state.filter == SearchFilter.channels) state = state.copyWith(filter: SearchFilter.all);
    await _run();
  }

  Future<void> clearTopic() async {
    state = state.copyWith(topic: () => null);
    if (searchWords(state.query).isEmpty) {
      clear();
    } else {
      await _run();
    }
  }

  Future<void> setFilter(SearchFilter f) async {
    if (f == state.filter) return;
    state = state.copyWith(filter: f);
    if (searchWords(state.query).isNotEmpty || state.topic != null) await _run();
  }

  /// Back to the start (recent searches and topics).
  void clear() {
    _debounce?.cancel();
    _seq++;
    state = SearchState(recent: state.recent, filter: state.filter);
  }

  Future<void> _run() async {
    final seq = ++_seq;
    final q = state.query, f = state.filter, topic = state.topic;
    state = state.copyWith(loading: true, error: () => null, result: () => null);
    try {
      final r = await ref.read(repositoryProvider).search(q, filter: f, topic: topic);
      if (!ref.mounted || seq != _seq) return;
      state = state.copyWith(loading: false, result: () => r);
      ref
          .read(eventsProvider)
          .log('search', surface: 'search', props: {'q': q, 'filter': f.name, 'topic': ?topic, 'videos': r.videos.length, 'channels': r.channels.length});
    } catch (e) {
      if (ref.mounted && seq == _seq) state = state.copyWith(loading: false, error: () => e);
    }
  }

  Future<void> loadMore() async {
    final r = state.result;
    if (r == null || r.nextCursor == null || state.loading || state.loadingMore) return;
    final seq = _seq;
    state = state.copyWith(loadingMore: true);
    try {
      final more = await ref.read(repositoryProvider).search(state.query, filter: state.filter, topic: state.topic, cursor: r.nextCursor);
      if (!ref.mounted || seq != _seq) return;
      final seen = {for (final v in r.videos) v.id};
      state = state.copyWith(
        loadingMore: false,
        result: () => SearchResult(
          videos: [...r.videos, ...more.videos.where((v) => !seen.contains(v.id))],
          channels: [...r.channels, ...more.channels.where((c) => !r.channels.any((x) => x.id == c.id))],
          nextCursor: more.nextCursor,
          matchedAnyWord: r.matchedAnyWord,
          spokenMatches: {...r.spokenMatches, ...more.spokenMatches},
        ),
      );
    } catch (_) {
      if (ref.mounted && seq == _seq) state = state.copyWith(loadingMore: false);
    }
  }

  /// Updates a channel's follow state inside the shown results.
  void patchChannel(String id, {bool? following}) {
    final r = state.result;
    if (r == null) return;
    state = state.copyWith(
      result: () => SearchResult(
        videos: r.videos,
        channels: [for (final c in r.channels) c.id == id ? c.copyWith(following: following) : c],
        nextCursor: r.nextCursor,
        matchedAnyWord: r.matchedAnyWord,
        spokenMatches: r.spokenMatches,
      ),
    );
  }

  Future<void> _remember(String q) async {
    final key = q.toLowerCase();
    final list = [q, ...state.recent.where((r) => r.toLowerCase() != key)].take(maxRecent).toList();
    state = state.copyWith(recent: list);
    await ref.read(localStoreProvider).setRecentSearches(list);
  }

  Future<void> removeRecent(String q) async {
    final list = state.recent.where((r) => r != q).toList();
    state = state.copyWith(recent: list);
    await ref.read(localStoreProvider).setRecentSearches(list);
  }

  Future<void> clearRecent() async {
    state = state.copyWith(recent: const []);
    await ref.read(localStoreProvider).setRecentSearches(const []);
  }
}

final searchControllerProvider = NotifierProvider.autoDispose<SearchQueryController, SearchState>(SearchQueryController.new);
