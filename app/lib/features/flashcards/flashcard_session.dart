import 'dart:math' as math;

import '../../core/words.dart';
import '../../models/fsrs.dart';
import '../../models/models.dart';

/// The order of cards in one flashcard session. "Study again" puts the card back a
/// few cards later so it comes back in the same session; "Got it" finishes it. Pure
/// logic (no widgets) so it is unit tested.
class FlashcardSession {
  FlashcardSession(List<String> keys) : _queue = [...keys], total = keys.length;

  /// Words due now, soonest first. When nothing is due, a practice round of the
  /// words coming up next ([practiceSize] at most) so the button never dead-ends.
  factory FlashcardSession.forWords(List<SavedWord> words, DateTime now, {int practiceSize = 20}) {
    final byDue = [...words]..sort((a, b) => a.flashcard.due.compareTo(b.flashcard.due));
    final due = byDue.where((w) => bucketOf(w, now) == WordBucket.review).toList();
    final picked = due.isNotEmpty ? due : byDue.take(practiceSize).toList();
    return FlashcardSession([for (final w in picked) w.key]).._practice = due.isEmpty;
  }

  /// How many cards later a "Study again" card comes back.
  static const requeueGap = 3;

  final int total;
  final List<String> _queue;
  final Set<String> _done = {};
  final List<_Step> _history = [];
  int gotIt = 0, studyAgain = 0;
  bool _practice = false;

  /// True when nothing was due and the session reviews upcoming words early.
  bool get practice => _practice;
  String? get current => _queue.isEmpty ? null : _queue.first;
  String? get upNext => _queue.length > 1 ? _queue[1] : null;
  bool get finished => _queue.isEmpty;
  bool get canUndo => _history.isNotEmpty;

  /// 1-based position for "4 of 12": cards answered so far + the one shown. Every
  /// answer moves it on, "Study again" included.
  int get position => _history.length + 1;

  /// The "12" of "4 of 12": the cards of the session, plus one for every "Study
  /// again" card that comes back.
  int get steps => math.max(_history.length + _queue.length, 1);

  /// Distinct words answered "Got it" by the end.
  int get finishedCount => _done.length;

  /// Records the answer to the current card. [record] is kept for undo.
  void answer(Rating rating, ReviewRecord? record) {
    final key = _queue.removeAt(0);
    _history.add(_Step(key: key, rating: rating, record: record, queue: [key, ..._queue], wasDone: _done.contains(key)));
    if (rating == Rating.again) {
      studyAgain++;
      _queue.insert(math.min(requeueGap, _queue.length), key);
    } else {
      gotIt++;
      _done.add(key);
    }
  }

  /// Drops the current card without an answer (the word was deleted meanwhile).
  void skip() {
    if (_queue.isNotEmpty) _done.add(_queue.removeAt(0));
  }

  /// Takes back the last answer: the card is shown again. Returns its review so the
  /// caller can restore the word's flashcard.
  ReviewRecord? undo() {
    if (_history.isEmpty) return null;
    final s = _history.removeLast();
    _queue
      ..clear()
      ..addAll(s.queue);
    if (s.rating == Rating.again) {
      studyAgain--;
    } else {
      gotIt--;
      if (!s.wasDone) _done.remove(s.key);
    }
    return s.record;
  }
}

class _Step {
  const _Step({required this.key, required this.rating, required this.record, required this.queue, required this.wasDone});
  final String key;
  final Rating rating;
  final ReviewRecord? record;
  final List<String> queue;
  final bool wasDone;
}
