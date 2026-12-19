import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../data/repository.dart';
import '../../models/models.dart';

class FeedState {
  const FeedState({this.items = const [], this.cursor, this.loading = false, this.error, this.loadedOnce = false});
  final List<VideoCard> items;
  final String? cursor;
  final bool loading, loadedOnce;
  final Object? error;

  bool get hasMore => cursor != null;
}

class FeedNotifier extends Notifier<FeedState> {
  FeedNotifier(this.tab);
  final FeedTab tab;

  @override
  FeedState build() {
    Future.microtask(refresh);
    return const FeedState(loading: true);
  }

  Future<void> refresh() async {
    state = FeedState(items: state.items, loading: true, loadedOnce: state.loadedOnce);
    try {
      final page = await ref.read(repositoryProvider).feed(tab);
      state = FeedState(items: page.items, cursor: page.nextCursor, loadedOnce: true);
    } catch (e) {
      state = FeedState(items: state.items, error: e, loadedOnce: true);
    }
  }

  Future<void> loadMore() async {
    if (state.loading || !state.hasMore) return;
    state = FeedState(items: state.items, cursor: state.cursor, loading: true, loadedOnce: true);
    try {
      final page = await ref.read(repositoryProvider).feed(tab, cursor: state.cursor);
      final seen = {for (final v in state.items) v.id};
      state = FeedState(
        items: [...state.items, ...page.items.where((v) => !seen.contains(v.id))],
        cursor: page.nextCursor,
        loadedOnce: true,
      );
    } catch (e) {
      state = FeedState(items: state.items, cursor: state.cursor, error: e, loadedOnce: true);
    }
  }
}

final feedProvider = NotifierProvider.family<FeedNotifier, FeedState, FeedTab>(FeedNotifier.new);

final continueProvider = FutureProvider<VideoCard?>((ref) => ref.read(repositoryProvider).continueWatching());
