import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/auth_service.dart';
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
    this.focusSeq = 0,
  });
  final List<Clip> items;
  final String? cursor;
  final bool loading, loadedOnce;
  final Object? error;
  final int index;

  /// Ranking request of each clip (logged with its events so the ranker can learn).
  final Map<String, String> requestIds;

  /// Bumped when a shared clip is put on screen ([ClipFeedNotifier.focus]): the pager
  /// jumps to [index].
  final int focusSeq;

  bool get hasMore => cursor != null;

  ClipFeedState copyWith({
    List<Clip>? items,
    String? Function()? cursor,
    bool? loading,
    Object? Function()? error,
    bool? loadedOnce,
    int? index,
    Map<String, String>? requestIds,
    int? focusSeq,
  }) => ClipFeedState(
    items: items ?? this.items,
    cursor: cursor != null ? cursor() : this.cursor,
    loading: loading ?? this.loading,
    error: error != null ? error() : this.error,
    loadedOnce: loadedOnce ?? this.loadedOnce,
    index: index ?? this.index,
    requestIds: requestIds ?? this.requestIds,
    focusSeq: focusSeq ?? this.focusSeq,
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

  /// A shared clip waiting for the first page (it goes first in it).
  Clip? _focused;

  Future<void> refresh() async {
    state = state.copyWith(loading: true, error: () => null);
    try {
      final page = await ref.read(repositoryProvider).clipsFeed(tab);
      final focused = _focused;
      _focused = null;
      state = ClipFeedState(
        items: [?focused, ...page.items.where((c) => c.id != focused?.id)],
        cursor: page.nextCursor,
        loadedOnce: true,
        requestIds: _ids(page),
        focusSeq: state.focusSeq + (focused != null ? 1 : 0),
      );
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

  /// Puts [clip] (opened from a shared link) on screen: at the learner's place in the
  /// feed, or first in the page still loading. The rest of the feed follows it.
  void focus(Clip clip) {
    final items = [...state.items]..removeWhere((c) => c.id == clip.id);
    if (!state.loadedOnce) _focused = clip;
    final at = state.index.clamp(0, items.length);
    items.insert(at, clip);
    state = state.copyWith(items: items, index: at, focusSeq: state.focusSeq + 1);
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
///
/// The device's list belongs to one identity. A guest's clips go with them into the
/// account they sign in to (the server merges the ones already sent; unsent saves are
/// sent with the account's token). When an account signs out, or another one signs
/// in, its clips are not shown to the next identity; its unsent saves wait on the
/// device until it signs in here again.
class SavedClipsNotifier extends Notifier<List<Clip>> {
  Map<String, bool> _pending = {};
  bool _syncing = false;
  String? _owner;
  bool _ownerGuest = true;

  /// At most this many signed-out accounts keep unsent saves on the device.
  static const maxParked = 5;

  @override
  List<Clip> build() {
    final l = ref.read(localStoreProvider);
    _pending = l.pendingClipSaves;
    final owner = l.savedClipsOwner;
    _owner = owner?.uid;
    _ownerGuest = owner?.guest ?? true;
    ref.listen(authStateProvider, (_, next) {
      final a = next.value;
      if (a != null && _adopt(a)) unawaited(sync());
    });
    Future.microtask(() => ref.mounted ? sync() : null);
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
    _adopt(ref.read(authServiceProvider).current);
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

  /// Makes [a] the owner of the device's list (see the class comment). Returns
  /// whether the owner changed.
  bool _adopt(AuthState a) {
    final uid = a.uid;
    if (uid == null) return false; // signed out: a guest identity comes next
    final guest = !a.signedIn;
    if (uid == _owner) {
      if (guest != _ownerGuest) {
        _ownerGuest = guest; // the guest linked a sign-in method: same account
        unawaited(ref.read(localStoreProvider).setSavedClipsOwner(uid, guest: guest));
      }
      return false;
    }
    final l = ref.read(localStoreProvider);
    final parked = l.parkedClipSaves;
    final previous = _owner;
    if (previous != null && !_ownerGuest) {
      if (_pending.isNotEmpty) {
        parked
          ..remove(previous)
          ..[previous] = _pending;
        while (parked.length > maxParked) {
          parked.remove(parked.keys.first);
        }
      }
      _pending = {};
      _unsavedHere.clear();
      state = [];
    }
    final back = parked.remove(uid);
    if (back != null) _pending = {...back, ..._pending};
    _owner = uid;
    _ownerGuest = guest;
    unawaited(() async {
      await l.setSavedClipsOwner(uid, guest: guest);
      await l.setSavedClips(state);
      await l.setPendingClipSaves(_pending);
      await l.setParkedClipSaves(parked);
    }());
    return true;
  }

  /// Sends pending saves to the server, oldest first; stops at the first network
  /// error, or when the identity changes meanwhile (the rest goes with its owner).
  Future<void> sync() async {
    if (!ref.mounted) return;
    final auth = ref.read(authServiceProvider);
    _adopt(auth.current);
    if (_syncing || _pending.isEmpty) return;
    final owner = _owner;
    _syncing = true;
    try {
      final repo = ref.read(repositoryProvider);
      for (final e in [..._pending.entries]) {
        if (auth.current.uid != owner || _owner != owner) return;
        try {
          await repo.saveClip(e.key, e.value);
        } on NotFoundException {
          // The clip is gone from the catalog: nothing to sync.
        } catch (_) {
          return; // offline or server error: retried later
        }
        if (!ref.mounted || _owner != owner) return;
        // A newer toggle of the same clip may have arrived while this one was in flight.
        if (_pending[e.key] == e.value) _pending = {..._pending}..remove(e.key);
      }
    } finally {
      _syncing = false;
      if (ref.mounted && _owner == owner) {
        await ref.read(localStoreProvider).setPendingClipSaves(_pending);
      } else if (ref.mounted && _pending.isNotEmpty) {
        unawaited(Future.microtask(sync)); // the new owner's saves
      }
    }
  }
}

final savedClipsProvider = NotifierProvider<SavedClipsNotifier, List<Clip>>(SavedClipsNotifier.new);

/// Follow changes made from the Clips tab (channel id -> following), so every clip of
/// that channel shows the new state at once.
class ClipFollowsNotifier extends Notifier<Map<String, bool>> {
  @override
  Map<String, bool> build() {
    // Follows saved anywhere else (player, channel page, search) show here too.
    final sub = ref.read(repositoryProvider).followChanges.listen((e) {
      if (state[e.$1] != e.$2) state = {...state, e.$1: e.$2};
    });
    ref.onDispose(sub.cancel);
    return const {};
  }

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
