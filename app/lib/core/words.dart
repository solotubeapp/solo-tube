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

enum SaveResult { saved, removed, limitReached }

/// A flashcard answer that can still be undone.
class ReviewRecord {
  const ReviewRecord({required this.id, required this.key, required this.before, required this.after});
  final String id, key;
  final FsrsCard before, after;
}

/// The FSRS scheduler the app uses; overridden in tests (no fuzz).
final fsrsSchedulerProvider = Provider<FsrsScheduler>((ref) => FsrsScheduler.app);

class SavedWordsNotifier extends Notifier<List<SavedWord>> {
  List<Map<String, dynamic>> _outbox = [];
  String _cursor = '0';
  String? _owner;
  bool _ownerGuest = true;
  bool _serverUnlimited = false;
  Future<void>? _running, _queued;
  int _sessions = 0;

  @override
  List<SavedWord> build() {
    final local = ref.read(localStoreProvider);
    final j = local.wordsSync;
    final words = _sorted(local.savedWords);
    if (j == null) {
      // Words saved before sync existed (wave 1): upload them once.
      _outbox = [for (final w in words) _putOp(w)];
    } else {
      _outbox = [for (final o in j['outbox'] as List? ?? const []) (o as Map).cast<String, dynamic>()];
      _cursor = j['cursor'] as String? ?? '0';
      _owner = j['owner'] as String?;
      _ownerGuest = j['owner_guest'] as bool? ?? true;
      _serverUnlimited = j['unlimited'] == true;
    }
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

  // ---------------------------------------------------------------- outbox

  Map<String, dynamic> _putOp(SavedWord w) => {'op': 'put', 'key': w.key, 'word': w.toJson()};

  /// Queues a save/delete; an unsent save or delete of the same word is superseded.
  void _enqueue(Map<String, dynamic> op) {
    _outbox.removeWhere((o) => o['op'] != 'review' && o['key'] == op['key']);
    _outbox.add(op);
  }

  Future<void> _commit(Map<String, dynamic> op) async {
    _enqueue(op);
    await _persist();
    unawaited(sync());
  }

  Future<void> _persist() async {
    final local = ref.read(localStoreProvider);
    await local.setSavedWords(state);
    await local.setWordsSync({'outbox': _outbox, 'cursor': _cursor, 'owner': _owner, 'owner_guest': _ownerGuest, 'unlimited': _serverUnlimited});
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
  /// they signed in to; a signed-out account's words are not copied to the new guest.
  void _switchOwner(String uid) {
    final previous = _owner;
    if (previous != null && !_ownerGuest) {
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
            await repo.putWord(SavedWord.fromJson((op['word'] as Map).cast<String, dynamic>()), lang);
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
        // The account's list filled up on another device while this one was offline:
        // the server keeps its list, so this word can't be kept.
        _outbox.remove(op);
        state = state.where((w) => w.key != op['key']).toList();
      } catch (e) {
        if (!_permanent(e)) rethrow;
        _outbox.remove(op); // the server will never accept it; don't block the queue
      }
      await _persist();
    }
  }

  Future<void> _pull() async {
    final repo = ref.read(repositoryProvider);
    final full = _cursor == '0';
    final live = <String>{};
    var cursor = _cursor;
    var words = {for (final w in state) w.key: w};
    while (true) {
      final d = await repo.wordsSince(cursor);
      if (!ref.mounted) return;
      _serverUnlimited = d.limit == null;
      final pending = {for (final o in _outbox) o['key']};
      for (final it in d.items) {
        final key = it.lemma.toLowerCase();
        if (!it.deleted) live.add(key);
        if (pending.contains(key)) continue; // our own change wins until it is sent
        if (it.deleted) {
          words.remove(key);
        } else {
          words[key] = it.word;
        }
      }
      cursor = d.cursor;
      if (!d.hasMore) break;
    }
    if (full) {
      final pending = {for (final o in _outbox) o['key']};
      words = {
        for (final e in words.entries)
          if (live.contains(e.key) || pending.contains(e.key)) e.key: e.value,
      };
    }
    _cursor = cursor;
    state = _sorted(words.values.toList());
    await _persist();
  }
}

final savedWordsProvider = NotifierProvider<SavedWordsNotifier, List<SavedWord>>(SavedWordsNotifier.new);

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
