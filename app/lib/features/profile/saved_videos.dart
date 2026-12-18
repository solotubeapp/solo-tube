import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/auth_service.dart';
import '../../core/providers.dart';
import '../../data/repository.dart';
import '../../models/models.dart';
import '../../models/profile_models.dart';

/// "Save for later" videos (Profile > Saved videos): written on the device first (works
/// offline and in the static preview), then synced to the account in the background
/// with idempotent calls; a failed sync is retried on the next change and launch.
/// When there is a backend, the account's list (saved on other devices too) replaces
/// the device's copy after every successful sync, with unsent changes laid on top.
///
/// The device's list belongs to one identity, like saved clips: a guest's saves go with
/// them into the account they sign in to; an account that signs out keeps its unsent
/// saves parked on the device until it signs in here again, and its list is not shown
/// to the next identity.
class SavedVideosNotifier extends Notifier<List<ListedVideo>> {
  Map<String, bool> _pending = {};
  Map<String, Map<String, bool>> _parked = {};
  String? _owner;
  bool _ownerGuest = true;
  bool _syncing = false;
  bool _again = false;

  /// At most this many signed-out accounts keep unsent saves on the device.
  static const maxParked = 5;

  /// Pages of the account's list kept on the device (20 per page).
  static const maxPages = 10;

  @override
  List<ListedVideo> build() {
    final j = ref.read(localStoreProvider).savedVideosSync ?? const {};
    _pending = ((j['pending'] as Map?) ?? const {}).cast<String, bool>();
    _parked = {for (final e in ((j['parked'] as Map?) ?? const {}).entries) '${e.key}': (e.value as Map).cast<String, bool>()};
    _owner = j['owner'] as String?;
    _ownerGuest = j['owner_guest'] as bool? ?? true;
    ref.listen(authStateProvider, (_, next) {
      final a = next.value;
      if (a != null && _adopt(a)) unawaited(sync());
    });
    Future.microtask(() => ref.mounted ? sync() : null);
    return [for (final v in (j['items'] as List? ?? const [])) ListedVideo.fromJson((v as Map).cast<String, dynamic>())];
  }

  bool isSaved(String videoId) => state.any((v) => v.video.id == videoId);

  /// Saves or unsaves [video]; returns the new saved state.
  Future<bool> toggle(VideoCard video) => setSaved(video, !isSaved(video.id));

  Future<bool> setSaved(VideoCard video, bool saved) async {
    _adopt(ref.read(authServiceProvider).current);
    final rest = state.where((v) => v.video.id != video.id);
    state = saved ? [ListedVideo(video, DateTime.now()), ...rest] : rest.toList();
    _pending = {..._pending, video.id: saved};
    await _persist();
    unawaited(sync());
    return saved;
  }

  Future<void> _persist() => ref.read(localStoreProvider).setSavedVideosSync({
    'items': [for (final v in state) v.toJson()],
    'pending': _pending,
    'owner': _owner,
    'owner_guest': _ownerGuest,
    if (_parked.isNotEmpty) 'parked': _parked,
  });

  /// Makes [a] the owner of the device's list. Returns whether the owner changed.
  bool _adopt(AuthState a) {
    final uid = a.uid;
    if (uid == null) return false; // signed out: a guest identity comes next
    final guest = !a.signedIn;
    if (uid == _owner) {
      if (guest != _ownerGuest) {
        _ownerGuest = guest; // the guest linked a sign-in method: same account
        unawaited(_persist());
      }
      return false;
    }
    final previous = _owner;
    if (previous != null && !_ownerGuest) {
      if (_pending.isNotEmpty) {
        _parked
          ..remove(previous)
          ..[previous] = _pending;
        while (_parked.length > maxParked) {
          _parked.remove(_parked.keys.first);
        }
      }
      _pending = {};
      state = [];
    }
    final back = _parked.remove(uid);
    if (back != null) _pending = {...back, ..._pending};
    _owner = uid;
    _ownerGuest = guest;
    unawaited(_persist());
    return true;
  }

  /// Sends unsent changes, oldest first, then (with a backend) adopts the account's
  /// list. Stops at the first network error, or when the identity changes meanwhile.
  Future<void> sync() async {
    if (!ref.mounted) return;
    final auth = ref.read(authServiceProvider);
    _adopt(auth.current);
    final repo = ref.read(repositoryProvider);
    if (!repo.syncsLearnerState) {
      if (_pending.isNotEmpty) {
        _pending = {}; // the device list is the whole store
        await _persist();
      }
      return;
    }
    if (_syncing) {
      _again = true;
      return;
    }
    final owner = _owner;
    _syncing = true;
    try {
      for (final e in [..._pending.entries]) {
        if (auth.current.uid != owner || _owner != owner) return;
        try {
          await repo.saveVideo(e.key, e.value);
        } on NotFoundException {
          // The video left the catalog: nothing to sync.
        } catch (_) {
          return; // offline or server error: retried later
        }
        if (!ref.mounted || _owner != owner) return;
        // A newer change of the same video may have arrived while this one was in flight.
        if (_pending[e.key] == e.value) _pending = {..._pending}..remove(e.key);
      }
      await _pull(repo, owner);
    } finally {
      _syncing = false;
      if (ref.mounted) {
        if (_owner == owner) await _persist();
        if (_again || _owner != owner) {
          _again = false;
          unawaited(Future.microtask(sync));
        }
      }
    }
  }

  Future<void> _pull(SoloRepository repo, String? owner) async {
    final items = <ListedVideo>[];
    String? cursor;
    try {
      for (var page = 0; page < maxPages; page++) {
        final p = await repo.savedVideos(cursor: cursor);
        items.addAll(p.items);
        cursor = p.nextCursor;
        if (cursor == null) break;
      }
    } catch (_) {
      return; // keep the device's copy
    }
    if (!ref.mounted || _owner != owner) return;
    // Changes made while the list was loading stay on top until they are sent.
    final local = {for (final v in state) v.video.id: v};
    final server = {for (final v in items) v.video.id};
    state = [
      for (final e in _pending.entries)
        if (e.value && !server.contains(e.key) && local[e.key] != null) local[e.key]!,
      for (final v in items)
        if (_pending[v.video.id] != false) v,
    ];
  }
}

final savedVideosProvider = NotifierProvider<SavedVideosNotifier, List<ListedVideo>>(SavedVideosNotifier.new);
