import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../data/repository.dart';
import '../../models/clip.dart';
import '../../models/models.dart';

/// One tab of the Clips feed: the clips loaded so far, the page cursor and the clip
/// the learner is on (kept when they switch tabs and come back).
class ClipFeedState {
  const ClipFeedState({
    this.items = const [],
    this.cursor,
    this.loading = false,
    this.error,
    this.loadedOnce = false,
    this.index = 0,
    this.requestIds = const {},
  });
  final List<Clip> items;
  final String? cursor;
  final bool loading, loadedOnce;
  final Object? error;
  final int index;

  /// Ranking request of each clip (logged with its events so the ranker can learn).
  final Map<String, String> requestIds;

  bool get hasMore => cursor != null;

  ClipFeedState copyWith({
    List<Clip>? items,
    String? Function()? cursor,
    bool? loading,
    Object? Function()? error,
    bool? loadedOnce,
    int? index,
    Map<String, String>? requestIds,
  }) => ClipFeedState(
    items: items ?? this.items,
    cursor: cursor != null ? cursor() : this.cursor,
    loading: loading ?? this.loading,
    error: error != null ? error() : this.error,
    loadedOnce: loadedOnce ?? this.loadedOnce,
    index: index ?? this.index,
    requestIds: requestIds ?? this.requestIds,
  );
}

class ClipFeedNotifier extends Notifier<ClipFeedState> {
  ClipFeedNotifier(this.tab);
  final ClipTab tab;

  /// Load the next page when the learner is this close to the end.
  static const prefetchDistance = 3;

  @override
  ClipFeedState build() {
    Future.microtask(refresh);
    return const ClipFeedState(loading: true);
  }

  Map<String, String> _ids(ClipPage p) => {
    if (p.requestId != null)
      for (final c in p.items) c.id: p.requestId!,
  };

  Future<void> refresh() async {
    state = state.copyWith(loading: true, error: () => null);
    try {
      final page = await ref.read(repositoryProvider).clipsFeed(tab);
      state = ClipFeedState(items: page.items, cursor: page.nextCursor, loadedOnce: true, requestIds: _ids(page));
    } catch (e) {
      state = state.copyWith(loading: false, error: () => e, loadedOnce: true);
    }
  }

  Future<void> loadMore() async {
    if (state.loading || !state.hasMore) return;
    state = state.copyWith(loading: true, error: () => null);
    try {
      final page = await ref.read(repositoryProvider).clipsFeed(tab, cursor: state.cursor);
      final seen = {for (final c in state.items) c.id};
      state = state.copyWith(
        items: [...state.items, ...page.items.where((c) => !seen.contains(c.id))],
        cursor: () => page.nextCursor,
        loading: false,
        requestIds: {...state.requestIds, ..._ids(page)},
      );
    } catch (e) {
      state = state.copyWith(loading: false, error: () => e);
    }
  }

  /// The learner is on clip [i]: remember it and prefetch the next page near the end.
  void setIndex(int i) {
    if (i == state.index) return;
    state = state.copyWith(index: i);
    if (i >= state.items.length - prefetchDistance) unawaited(loadMore());
  }
}

final clipsFeedProvider = NotifierProvider.family<ClipFeedNotifier, ClipFeedState, ClipTab>(ClipFeedNotifier.new);

/// Saved clips: written on the device first (works offline and in the static
/// preview), then synced to the account in the background with idempotent calls; a
/// failed sync is retried on the next save and the next launch.
class SavedClipsNotifier extends Notifier<List<Clip>> {
  Map<String, bool> _pending = {};
  bool _syncing = false;

  @override
  List<Clip> build() {
    final l = ref.read(localStoreProvider);
    _pending = l.pendingClipSaves;
    if (_pending.isNotEmpty) Future.microtask(sync);
    return l.savedClips;
  }

  /// Saved state of [clip]: the device's answer wins over the server's flag.
  bool isSaved(Clip clip) {
    if (state.any((c) => c.id == clip.id)) return true;
    return clip.saved && _pending[clip.id] != false && !_unsavedHere.contains(clip.id);
  }

  final _unsavedHere = <String>{};

  /// Saves or unsaves [clip]; returns the new saved state.
  Future<bool> toggle(Clip clip) async {
    final saved = !isSaved(clip);
    if (saved) {
      _unsavedHere.remove(clip.id);
      state = [clip.copyWith(saved: true, savedAt: DateTime.now()), ...state.where((c) => c.id != clip.id)];
    } else {
      _unsavedHere.add(clip.id);
      state = state.where((c) => c.id != clip.id).toList();
    }
    _pending = {..._pending, clip.id: saved};
    final l = ref.read(localStoreProvider);
    await l.setSavedClips(state);
    await l.setPendingClipSaves(_pending);
    unawaited(sync());
    return saved;
  }

  /// Sends pending saves to the server, oldest first; stops at the first network error.
  Future<void> sync() async {
    if (_syncing || _pending.isEmpty) return;
    _syncing = true;
    try {
      final repo = ref.read(repositoryProvider);
      for (final e in [..._pending.entries]) {
        try {
          await repo.saveClip(e.key, e.value);
        } on NotFoundException {
          // The clip is gone from the catalog: nothing to sync.
        } catch (_) {
          return; // offline or server error: retried later
        }
        // A newer toggle of the same clip may have arrived while this one was in flight.
        if (_pending[e.key] == e.value) _pending = {..._pending}..remove(e.key);
      }
    } finally {
      _syncing = false;
      await ref.read(localStoreProvider).setPendingClipSaves(_pending);
    }
  }
}

final savedClipsProvider = NotifierProvider<SavedClipsNotifier, List<Clip>>(SavedClipsNotifier.new);

/// Follow changes made from the Clips tab (channel id -> following), so every clip of
/// that channel shows the new state at once.
class ClipFollowsNotifier extends Notifier<Map<String, bool>> {
  @override
  Map<String, bool> build() => const {};

  bool isFollowing(Clip clip) => state[clip.channel.id] ?? clip.following;

  /// Optimistic follow / unfollow; reverts and rethrows when the server refuses.
  Future<void> set(Clip clip, bool follow) async {
    final before = state;
    state = {...state, clip.channel.id: follow};
    try {
      await ref.read(repositoryProvider).setFollow(clip.channel.id, follow);
    } catch (_) {
      state = before;
      rethrow;
    }
  }
}

final clipFollowsProvider = NotifierProvider<ClipFollowsNotifier, Map<String, bool>>(ClipFollowsNotifier.new);

/// The full subtitle track of a video (clips show a window of it). Kept while any
/// clip of the video is on screen.
final clipTrackProvider = FutureProvider.autoDispose.family<List<Cue>, (String, String)>((ref, key) {
  return ref.read(repositoryProvider).subtitles(key.$1, key.$2);
});
