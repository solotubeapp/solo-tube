import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../models/fsrs.dart';
import '../models/learning.dart';
import '../models/models.dart';
import 'entitlements.dart';
import 'providers.dart';
import 'streak.dart';

/// Saved words + flashcards, offline-first. Every change is applied on the device at
/// once and queued in an outbox that is pushed to the server in the background (all
/// writes are idempotent), then changes from other devices are pulled with a cursor.
/// In static mode ([SoloRepository.syncsLearnerState] false) nothing leaves the device.
///
/// No path drops a learner's word without telling them: a word the server refuses
/// (a Free list already full on the account) stays on this device, listed in
/// [wordsOverLimitProvider], and is sent again once there is room; changes not yet
/// sent when an account signs out are kept for that account and sent when it signs
/// in again on this device.

enum SaveResult { saved, removed, limitReached }

/// A flashcard answer that can still be undone.
class ReviewRecord {
  const ReviewRecord({required this.id, required this.key, required this.before, required this.after});
  final String id, key;
  final FsrsCard before, after;
}

/// The FSRS scheduler the app uses; overridden in tests (no fuzz).
final fsrsSchedulerProvider = Provider<FsrsScheduler>((ref) => FsrsScheduler.app);

/// Keys of saved words kept only on this device because the account's Free list on
/// the server is full (see [SavedWordsNotifier]). The words list shows them.
class WordsOverLimit extends Notifier<Set<String>> {
  @override
  Set<String> build() => Set.unmodifiable({for (final k in ref.read(localStoreProvider).wordsSync?['over_limit'] as List? ?? const []) '$k'});

  void _set(Set<String> keys) {
    if (keys.length != state.length || !keys.containsAll(state)) state = Set.unmodifiable(keys);
  }
}

final wordsOverLimitProvider = NotifierProvider<WordsOverLimit, Set<String>>(WordsOverLimit.new);

class SavedWordsNotifier extends Notifier<List<SavedWord>> {
  List<Map<String, dynamic>> _outbox = [];
  String _cursor = '0';
  String? _owner;
  bool _ownerGuest = true;
  bool _serverUnlimited = false;
  Set<String> _overLimit = {};
  (int?, int?)? _requeuedAt; // the server's (limit, count) when over-limit words were last re-sent

  /// Unsent changes of accounts that signed out on this device, by uid.
  Map<String, List<Map<String, dynamic>>> _parked = {};
  Future<void>? _running, _queued;
  int _sessions = 0;

  @override
  List<SavedWord> build() {
    final local = ref.read(localStoreProvider);
    final j = local.wordsSync;
    final words = _sorted(local.savedWords);
    if (j == null) {
      // Words saved before sync existed (wave 1): upload them once, marked legacy so a
      // Free account keeps all of them even past the Free cap.
      _outbox = [for (final w in words) _putOp(w, legacy: true)];
    } else {
      _outbox = [for (final o in j['outbox'] as List? ?? const []) (o as Map).cast<String, dynamic>()];
      _cursor = j['cursor'] as String? ?? '0';
      _owner = j['owner'] as String?;
      _ownerGuest = j['owner_guest'] as bool? ?? true;
      _serverUnlimited = j['unlimited'] == true;
      _overLimit = {for (final k in j['over_limit'] as List? ?? const []) '$k'};
      _parked = {
        for (final e in ((j['parked'] as Map?) ?? const {}).entries) '${e.key}': [for (final o in e.value as List) (o as Map).cast<String, dynamic>()],
      };
    }
    _publishOverLimit();
    ref.listen(authStateProvider, (_, _) => unawaited(sync()));
    Future.microtask(() => ref.mounted ? sync() : null);
    return words;
  }

  static List<SavedWord> _sorted(List<SavedWord> l) => [...l]..sort((a, b) => b.savedAt.compareTo(a.savedAt));

  /// Whether the learner can keep more than the Free number of words.
  bool get unlimited => ref.read(entitlementProvider).isPremium || _serverUnlimited;

  bool contains(String lemma) => state.any((w) => w.key == lemma.toLowerCase());

  SavedWord? find(String lemma) {
    final k = lemma.toLowerCase();
    for (final w in state) {
      if (w.key == k) return w;
    }
    return null;
  }

  /// Saves [w], or removes it if it is already saved.
  Future<SaveResult> toggle(SavedWord w) async {
    if (contains(w.key)) {
      await remove(w.key);
      return SaveResult.removed;
    }
    return save(w);
  }

  /// Saves a word. A Free learner with a full list gets [SaveResult.limitReached].
  Future<SaveResult> save(SavedWord w) async {
    if (contains(w.key)) return SaveResult.saved;
    if (!unlimited && state.length >= FreeLimits.savedWords) return SaveResult.limitReached;
    state = [w, ...state];
    await _commit(_putOp(w));
    return SaveResult.saved;
  }

  /// Deletes a word and returns it, so the caller can offer undo ([restore]).
  Future<SavedWord?> remove(String lemma) async {
    final w = find(lemma);
    if (w == null) return null;
    state = state.where((x) => x.key != w.key).toList();
    _dropOverLimit({w.key});
    await _commit({'op': 'delete', 'key': w.key});
    return w;
  }

  /// Brings back a word removed with [remove], flashcard state included. It was
  /// already counted, so the Free limit does not apply.
  Future<void> restore(SavedWord w) async {
    if (contains(w.key)) return;
    state = _sorted([w, ...state]);
    await _commit(_putOp(w));
  }

  /// Deletes every mastered word (frees space on a full Free list).
  Future<int> removeMastered() async {
    final now = ref.read(clockProvider)();
    final gone = state.where((w) => bucketOf(w, now) == WordBucket.mastered).toList();
    if (gone.isEmpty) return 0;
    final keys = {for (final w in gone) w.key};
    state = state.where((w) => !keys.contains(w.key)).toList();
    _dropOverLimit(keys);
    for (final k in keys) {
      _enqueue({'op': 'delete', 'key': k});
    }
    await _persist();
    unawaited(sync());
    return gone.length;
  }

  /// Answers a flashcard. The card is rescheduled on the device (FSRS) and the answer
  /// queued for the server; returns null if the word is gone.
  ReviewRecord? review(String lemma, Rating rating, {Duration? took}) {
    final w = find(lemma);
    if (w == null) return null;
    final now = ref.read(clockProvider)();
    final before = w.flashcard;
    final after = ref.read(fsrsSchedulerProvider).review(before, rating, now);
    final id = const Uuid().v4();
    state = [for (final x in state) x.key == w.key ? x.withCard(after) : x];
    _outbox.add({
      'op': 'review',
      'id': id,
      'key': w.key,
      'rating': rating.value,
      'reviewed_at': now.toUtc().toIso8601String(),
      if (took != null) 'duration_ms': took.inMilliseconds,
      'card': after.toJson(),
    });
    unawaited(_persist());
    unawaited(ref.read(streakProvider.notifier).recordActivity(ActivityKind.review));
    if (_sessions == 0) unawaited(sync());
    return ReviewRecord(id: id, key: w.key, before: before, after: after);
  }

  /// Takes back an answer that has not been sent yet (answers are held while a
  /// flashcard session is open). Returns false if it was already sent.
  bool undoReview(ReviewRecord r) {
    final i = _outbox.indexWhere((o) => o['op'] == 'review' && o['id'] == r.id);
    if (i < 0) return false;
    _outbox.removeAt(i);
    state = [for (final x in state) x.key == r.key ? x.withCard(r.before) : x];
    unawaited(_persist());
    return true;
  }

  /// While a session is open, answers stay on the device (so the last one can be
  /// undone) and are sent in one batch when it ends.
  void beginSession() => _sessions++;

  void endSession() {
    if (_sessions > 0) _sessions--;
    if (_sessions == 0 && ref.mounted) unawaited(sync());
  }

  // ---------------------------------------------------------------- over the limit

  void _publishOverLimit() {
    final keys = {..._overLimit};
    // Not during build (the provider may be read by a widget being built).
    Future.microtask(() {
      if (ref.mounted) ref.read(wordsOverLimitProvider.notifier)._set(keys);
    });
  }

  void _dropOverLimit(Set<String> keys) {
    if (_overLimit.any(keys.contains)) {
      _overLimit.removeAll(keys);
      _publishOverLimit();
    }
  }

  /// Puts words kept only on this device back in the queue while the account has
  /// room for them (Premium, or words deleted), most recently saved first.
  /// Tried once per server state, so a server that keeps refusing cannot make the
  /// app loop.
  bool _requeueOverLimit(int? limit, int? count) {
    if (_overLimit.isEmpty || _requeuedAt == (limit, count)) return false;
    final room = limit == null ? _overLimit.length : limit - (count ?? limit);
    if (room <= 0) return false;
    _requeuedAt = (limit, count);
    final waiting = state.where((w) => _overLimit.contains(w.key)).toList(); // newest first
    _overLimit.removeWhere((k) => !waiting.any((w) => w.key == k)); // gone from the list
    for (final w in waiting.take(room)) {
      _overLimit.remove(w.key);
      _enqueue(_putOp(w));
    }
    _publishOverLimit();
    return true;
  }

  // ---------------------------------------------------------------- outbox

  Map<String, dynamic> _putOp(SavedWord w, {bool legacy = false}) => {'op': 'put', 'key': w.key, 'word': w.toJson(), if (legacy) 'legacy': true};

  /// Queues a save/delete; an unsent save or delete of the same word is superseded.
  /// A word still waiting for its one-time legacy (wave 1) upload keeps that mark
  /// through later changes (e.g. remove + undo) until it reaches the server.
  void _enqueue(Map<String, dynamic> op) {
    final legacy = _outbox.any((o) => o['op'] != 'review' && o['key'] == op['key'] && o['legacy'] == true);
    _outbox.removeWhere((o) => o['op'] != 'review' && o['key'] == op['key']);
    _outbox.add(legacy ? {...op, 'legacy': true} : op);
  }

  Future<void> _commit(Map<String, dynamic> op) async {
    _enqueue(op);
    await _persist();
    unawaited(sync());
  }

  Future<void> _persist() async {
    final local = ref.read(localStoreProvider);
    await local.setSavedWords(state);
    await local.setWordsSync({
      'outbox': _outbox,
      'cursor': _cursor,
      'owner': _owner,
      'owner_guest': _ownerGuest,
      'unlimited': _serverUnlimited,
      'over_limit': _overLimit.toList(),
      if (_parked.isNotEmpty) 'parked': _parked,
    });
  }

  /// Number of changes waiting to be sent (for tests and diagnostics).
  int get pendingChanges => _outbox.length;

  // ---------------------------------------------------------------- sync

  /// Pushes queued changes, then pulls changes from other devices. Safe to call any
  /// time: overlapping calls coalesce, and failures leave the outbox for next time.
  Future<void> sync() {
    if (!ref.read(repositoryProvider).syncsLearnerState) {
      // Nothing to send to: keep only what undo may still need (answers of the open session).
      final before = _outbox.length;
      _outbox.removeWhere((o) => _sessions == 0 || o['op'] != 'review');
      return _outbox.length == before ? Future.value() : _persist();
    }
    final running = _running;
    if (running != null) {
      // A pass is in flight and may have missed the latest change: one more pass
      // after it, shared by every caller that asks meanwhile.
      return _queued ??= running.then((_) {
        _queued = null;
        return ref.mounted ? sync() : null;
      });
    }
    return _running = _sync().whenComplete(() => _running = null);
  }

  Future<void> _sync() async {
    try {
      final auth = ref.read(authServiceProvider).current;
      if (auth.uid == null) return;
      if (_owner != auth.uid) {
        _switchOwner(auth.uid!);
        await _persist();
      }
      _ownerGuest = !auth.signedIn;
      await _push();
      if (!ref.mounted) return;
      await _pull();
    } catch (_) {
      // Offline or server error: everything stays queued.
    }
  }

  /// Another identity on this device. A guest's words go with them into the account
  /// they signed in to. A signed-out account's words are not copied to the new
  /// identity, but its unsent changes (and words the server could not take yet) are
  /// kept for it and sent when it signs in again here.
  void _switchOwner(String uid) {
    final previous = _owner;
    if (previous != null && !_ownerGuest) {
      final unsent = [
        ...?_parked[previous],
        ..._outbox,
        for (final w in state)
          if (_overLimit.contains(w.key) && !_outbox.any((o) => o['op'] == 'put' && o['key'] == w.key)) _putOp(w),
      ];
      if (unsent.isNotEmpty) _parked[previous] = unsent;
      _outbox = [];
      state = [];
    } else if (previous != null) {
      final queued = {
        for (final o in _outbox)
          if (o['op'] == 'put') o['key'],
      };
      for (final w in state) {
        if (!queued.contains(w.key)) _outbox.add(_putOp(w));
      }
    }
    _overLimit = {};
    _publishOverLimit();
    // This account's changes from an earlier session on this device go out first.
    final back = _parked.remove(uid);
    if (back != null) {
      final words = {for (final w in state) w.key: w};
      final mine = _outbox;
      _outbox = [];
      for (final op in back) {
        if (op['op'] == 'review') {
          _outbox.add(op);
        } else {
          _enqueue(op);
        }
      }
      for (final op in mine) {
        if (op['op'] == 'review') {
          _outbox.add(op);
        } else {
          _enqueue(op);
        }
      }
      for (final op in back) {
        if (op['op'] == 'put') {
          final w = SavedWord.fromJson((op['word'] as Map).cast<String, dynamic>());
          words.putIfAbsent(w.key, () => w);
        }
      }
      state = _sorted(words.values.toList());
    }
    _owner = uid;
    _cursor = '0';
    _serverUnlimited = false;
  }

  static bool _permanent(Object e) {
    final code = e is DioException ? e.response?.statusCode : null;
    return code != null && code >= 400 && code < 500 && code != 401 && code != 408 && code != 429;
  }

  Future<void> _push() async {
    final repo = ref.read(repositoryProvider);
    final lang = ref.read(profileProvider).nativeLang;
    final ops = [..._outbox];
    for (var i = 0; i < ops.length; i++) {
      final op = ops[i];
      if (!_outbox.contains(op)) continue; // superseded or undone meanwhile
      try {
        switch (op['op']) {
          case 'put':
            await repo.putWord(SavedWord.fromJson((op['word'] as Map).cast<String, dynamic>()), lang, legacy: op['legacy'] == true);
            _outbox.remove(op);
          case 'delete':
            await repo.deleteWord(op['key'] as String);
            _outbox.remove(op);
          case 'review':
            if (_sessions > 0) continue;
            final batch = [
              for (var k = i; k < ops.length && ops[k]['op'] == 'review'; k++)
                if (_outbox.contains(ops[k])) ops[k],
            ].take(200).toList();
            await repo.postReviews([
              for (final r in batch)
                {'id': r['id'], 'lemma': r['key'], 'rating': r['rating'], 'reviewed_at': r['reviewed_at'], 'duration_ms': r['duration_ms'], 'card': r['card']},
            ]);
            for (final r in batch) {
              _outbox.remove(r);
            }
            i += batch.length - 1;
          default:
            _outbox.remove(op);
        }
      } on WordLimitException {
        // The account's list on the server is full (filled on another device, or a
        // guest list merged into it). The word stays on this device, shown as over
        // the limit, and is sent again when there is room.
        _outbox.remove(op);
        if (state.any((w) => w.key == op['key'])) {
          _overLimit.add(op['key'] as String);
          _publishOverLimit();
        }
      } catch (e) {
        if (!_permanent(e)) rethrow;
        _outbox.remove(op); // the server will never accept it; don't block the queue
      }
      await _persist();
    }
  }

  /// Pulls changes after the cursor and merges them into the list as it is when the
  /// pull ends, so words saved, removed or reviewed on this device while the pull was
  /// in flight (still queued) are kept.
  Future<void> _pull() async {
    final repo = ref.read(repositoryProvider);
    final full = _cursor == '0';
    final owner = _owner;
    final live = <String>{};
    final changes = <String, SavedWord?>{}; // null = deleted on the server
    var cursor = _cursor;
    WordsDelta d;
    while (true) {
      d = await repo.wordsSince(cursor);
      if (!ref.mounted) return;
      for (final it in d.items) {
        final key = it.lemma.toLowerCase();
        if (it.deleted) {
          live.remove(key);
          changes[key] = null;
        } else {
          live.add(key);
          changes[key] = it.word;
        }
      }
      cursor = d.cursor;
      if (!d.hasMore) break;
    }
    if (_owner != owner) return; // another identity meanwhile: its own pass pulls
    _serverUnlimited = d.limit == null;
    final pending = {for (final o in _outbox) o['key']};
    final words = {for (final w in state) w.key: w};
    var overLimitChanged = false;
    for (final e in changes.entries) {
      if (pending.contains(e.key)) continue; // our own change wins until it is sent
      final w = e.value;
      if (w == null) {
        if (!_overLimit.contains(e.key)) words.remove(e.key);
      } else {
        words[e.key] = w;
        overLimitChanged |= _overLimit.remove(e.key); // on the server now
      }
    }
    if (full) {
      words.removeWhere((k, _) => !live.contains(k) && !pending.contains(k) && !_overLimit.contains(k));
    }
    _cursor = cursor;
    state = _sorted(words.values.toList());
    if (overLimitChanged) _publishOverLimit();
    final requeued = _requeueOverLimit(d.limit, d.count);
    await _persist();
    if (requeued) unawaited(sync());
  }
}

final savedWordsProvider = NotifierProvider<SavedWordsNotifier, List<SavedWord>>(SavedWordsNotifier.new);

/// Sends queued words, flashcard answers and streak days before the account signs
/// out, while its token still works. Best effort: whatever cannot be sent now is kept
/// on the device for that account and sent when it signs in here again.
Future<void> flushLearnerState(WidgetRef ref, {Duration timeout = const Duration(seconds: 4)}) async {
  try {
    await Future.wait([ref.read(savedWordsProvider.notifier).sync(), ref.read(streakProvider.notifier).sync()]).timeout(timeout);
  } catch (_) {
    // Offline or slow: the changes stay parked for the account.
  }
}

// ---------------------------------------------------------------- word buckets

enum WordBucket { review, learning, mastered }

/// A card counts as mastered once FSRS expects it to be remembered for three weeks.
const masteredStabilityDays = 21.0;

/// Due now -> review; long-term memory -> mastered; anything else is still learning.
WordBucket bucketOf(SavedWord w, DateTime now) {
  final c = w.flashcard;
  if (!c.due.isAfter(now.toUtc())) return WordBucket.review;
  if (c.state == CardState.review && (c.stability ?? 0) >= masteredStabilityDays) return WordBucket.mastered;
  return WordBucket.learning;
}

/// "Due today", "Tomorrow", "In 3 days", "In 1 week"... or "Mastered".
String dueLabel(SavedWord w, DateTime now) {
  if (bucketOf(w, now) == WordBucket.mastered) return 'Mastered';
  final due = w.flashcard.due.toLocal();
  final today = DateTime(now.year, now.month, now.day);
  final days = (DateTime(due.year, due.month, due.day).difference(today).inHours / 24).round();
  if (days <= 0) return 'Due today';
  if (days == 1) return 'Tomorrow';
  if (days < 7) return 'In $days days';
  if (days < 14) return 'In 1 week';
  if (days < 30) return 'In ${days ~/ 7} weeks';
  if (days < 60) return 'In 1 month';
  if (days < 365) return 'In ${days ~/ 30} months';
  return 'In ${days ~/ 365} year${days >= 730 ? 's' : ''}';
}

/// Ticks every minute so due counts move on their own.
class MinuteClock extends Notifier<DateTime> {
  Timer? _t;

  @override
  DateTime build() {
    _t = Timer.periodic(const Duration(minutes: 1), (_) => state = ref.read(clockProvider)());
    ref.onDispose(() => _t?.cancel());
    return ref.read(clockProvider)();
  }
}

final minuteClockProvider = NotifierProvider<MinuteClock, DateTime>(MinuteClock.new);

/// Words due for review now (the Words tab badge).
final dueWordsCountProvider = Provider<int>((ref) {
  final now = ref.watch(minuteClockProvider);
  return ref.watch(savedWordsProvider).where((w) => bucketOf(w, now) == WordBucket.review).length;
});

// ---------------------------------------------------------------- flashcard front side

enum FlashcardFront { english, native }

/// Settings > Learning > "Flashcard front side" (device + account settings).
class FlashcardFrontNotifier extends Notifier<FlashcardFront> {
  @override
  FlashcardFront build() => ref.read(localStoreProvider).settings['flashcard_front'] == 'native' ? FlashcardFront.native : FlashcardFront.english;

  Future<void> set(FlashcardFront v) async {
    state = v;
    final value = v == FlashcardFront.native ? 'native' : 'en';
    await ref.read(localStoreProvider).mergeSettings({'flashcard_front': value});
    try {
      await ref.read(repositoryProvider).updateSettings({'flashcard_front': value});
    } catch (_) {
      // Offline: the device keeps the choice.
    }
  }
}

final flashcardFrontProvider = NotifierProvider<FlashcardFrontNotifier, FlashcardFront>(FlashcardFrontNotifier.new);
