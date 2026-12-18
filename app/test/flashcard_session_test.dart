import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/features/flashcards/flashcard_session.dart';
import 'package:solo_tube/models/fsrs.dart';

import 'support/fakes.dart';

void main() {
  test('Got it finishes a card; Study again brings it back three cards later', () {
    final s = FlashcardSession(['a', 'b', 'c', 'd', 'e']);
    expect((s.position, s.steps), (1, 5));
    s.answer(Rating.again, null); // a -> after b, c, d
    expect(s.current, 'b');
    expect(s.studyAgain, 1);
    expect((s.position, s.steps), (2, 6), reason: 'Study again moves the counter on and adds the card that comes back');
    s.answer(Rating.good, null);
    s.answer(Rating.good, null);
    s.answer(Rating.good, null);
    expect(s.current, 'a');
    expect((s.position, s.steps), (5, 6));
    s.answer(Rating.good, null);
    s.answer(Rating.good, null);
    expect(s.finished, isTrue);
    expect((s.gotIt, s.studyAgain, s.finishedCount), (5, 1, 5));
  });

  test('a failed card near the end comes back at the end', () {
    final s = FlashcardSession(['a', 'b']);
    s.answer(Rating.again, null);
    expect(s.current, 'b');
    s.answer(Rating.good, null);
    expect(s.current, 'a');
    s.answer(Rating.again, null);
    expect(s.current, 'a');
  });

  test('undo restores the queue, the counters and the position', () {
    final s = FlashcardSession(['a', 'b', 'c']);
    expect(s.canUndo, isFalse);
    s.answer(Rating.good, null);
    s.answer(Rating.again, null);
    expect(s.undo(), isNull);
    expect((s.current, s.gotIt, s.studyAgain, s.position), ('b', 1, 0, 2));
    s.undo();
    expect((s.current, s.gotIt, s.position), ('a', 0, 1));
    expect(s.canUndo, isFalse);
  });

  test('undo of a re-shown card that was already finished keeps it finished once', () {
    final s = FlashcardSession(['a']);
    s.answer(Rating.again, null);
    s.answer(Rating.good, null);
    expect(s.finished, isTrue);
    s.undo();
    expect(s.current, 'a');
    expect(s.finishedCount, 0);
  });

  test('due words first, soonest first; practice round when nothing is due', () {
    final now = DateTime.utc(2026, 12, 18, 10);
    final words = [
      word('later', card: reviewCard(now, inDays: 3)),
      word('overdue', card: reviewCard(now, inDays: -2)),
      word('due', card: reviewCard(now, inDays: -0.1)),
      word('soon', card: reviewCard(now, inDays: 1)),
    ];
    final s = FlashcardSession.forWords(words, now);
    expect(s.total, 2);
    expect(s.current, 'overdue');
    expect(s.practice, isFalse);
    final p = FlashcardSession.forWords(words.where((w) => w.flashcard.due.isAfter(now)).toList(), now, practiceSize: 1);
    expect(p.practice, isTrue);
    expect(p.current, 'soon');
    expect(p.total, 1);
  });
}
