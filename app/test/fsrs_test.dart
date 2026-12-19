import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/models/fsrs.dart';

// Vectors from the reference implementation (open-spaced-repetition/py-fsrs, FSRS-6
// default parameters): tests/test_basic.py and values printed by its Scheduler.
FsrsScheduler reference({bool fuzz = false}) =>
    FsrsScheduler(learningSteps: const [Duration(minutes: 1), Duration(minutes: 10)], relearningSteps: const [Duration(minutes: 10)], enableFuzzing: fuzz);

final t0 = DateTime.utc(2022, 11, 29, 12, 30);

void main() {
  const g = Rating.good, a = Rating.again;

  test('interval history matches py-fsrs test_review_card', () {
    final s = reference();
    var card = FsrsCard.fresh(t0);
    var at = t0;
    final ivl = <int>[];
    for (final r in [g, g, g, g, g, g, a, a, g, g, g, g, g]) {
      card = s.review(card, r, at);
      ivl.add(card.due.difference(card.lastReview!).inDays);
      at = card.due;
    }
    expect(ivl, [0, 2, 11, 46, 163, 498, 0, 0, 2, 4, 7, 12, 21]);
  });

  test('stability and difficulty match py-fsrs step by step', () {
    final s = reference();
    var card = FsrsCard.fresh(t0);
    var at = t0;
    // (state, stability, difficulty) after each review of test_review_card.
    const want = [
      (CardState.learning, 2.3065, 2.118104),
      (CardState.review, 2.3065, 2.111214),
      (CardState.review, 10.971048, 2.104331),
      (CardState.review, 46.316858, 2.097455),
      (CardState.review, 162.999816, 2.090586),
      (CardState.review, 497.876555, 2.083724),
      (CardState.relearning, 6.890413, 7.383202),
      (CardState.relearning, 2.154598, 9.125105),
      (CardState.review, 2.154598, 9.111208),
      (CardState.review, 3.983123, 9.097325),
      (CardState.review, 7.236254, 9.083456),
      (CardState.review, 12.483044, 9.069601),
      (CardState.review, 20.770357, 9.05576),
    ];
    final ratings = [g, g, g, g, g, g, a, a, g, g, g, g, g];
    for (var i = 0; i < ratings.length; i++) {
      card = s.review(card, ratings[i], at);
      expect(card.state, want[i].$1, reason: 'review $i');
      expect(card.stability, closeTo(want[i].$2, 1e-5), reason: 'stability $i');
      expect(card.difficulty, closeTo(want[i].$3, 1e-5), reason: 'difficulty $i');
      at = card.due;
    }
    expect(card.reps, 13);
    expect(card.lapses, 1);
  });

  test('memo state matches py-fsrs test_memo_state (fuzz does not change S/D)', () {
    final s = reference(fuzz: true);
    var card = FsrsCard.fresh(t0);
    var at = t0;
    final gaps = [0, 0, 1, 3, 8, 21];
    final ratings = [a, g, g, g, g, g];
    for (var i = 0; i < ratings.length; i++) {
      at = at.add(Duration(days: gaps[i]));
      card = s.review(card, ratings[i], at);
    }
    expect(card.stability, closeTo(53.62691, 1e-4));
    expect(card.difficulty, closeTo(6.3574867, 1e-4));
  });

  test('late and same-day reviews match py-fsrs', () {
    final s = reference();
    var card = FsrsCard.fresh(t0);
    var at = t0;
    const gaps = [0, 30, 600, 2 * 86400, 10 * 86400, 3600];
    final ratings = [g, a, g, g, a, g];
    const want = [
      (CardState.learning, 2.3065, 2.118104, 600),
      (CardState.learning, 0.775084, 7.394503, 60),
      (CardState.learning, 0.828165, 7.382337, 600),
      (CardState.review, 3.754858, 7.370183, 345600),
      (CardState.relearning, 0.89399, 9.120825, 600),
      (CardState.review, 0.946285, 9.106933, 86400),
    ];
    for (var i = 0; i < ratings.length; i++) {
      at = at.add(Duration(seconds: gaps[i]));
      card = s.review(card, ratings[i], at);
      expect(card.state, want[i].$1, reason: 'state $i');
      expect(card.stability, closeTo(want[i].$2, 1e-5), reason: 'stability $i');
      expect(card.difficulty, closeTo(want[i].$3, 1e-5), reason: 'difficulty $i');
      expect(card.due.difference(at).inSeconds, want[i].$4, reason: 'interval $i');
    }
  });

  test('ten Easy answers drive difficulty to the minimum', () {
    final s = reference();
    var card = FsrsCard.fresh(t0);
    for (var i = 0; i < 10; i++) {
      card = s.review(card, Rating.easy, t0.add(Duration(microseconds: i)));
    }
    expect(card.difficulty, 1.0);
  });

  test('stability never drops below the minimum', () {
    final s = reference();
    var card = FsrsCard.fresh(t0);
    for (var i = 0; i < 300; i++) {
      card = s.review(card, a, card.due.add(const Duration(days: 1)));
      expect(card.stability, greaterThanOrEqualTo(0.001));
    }
  });

  test('retrievability is 0 for a new card and between 0 and 1 after reviews', () {
    final s = reference();
    var card = FsrsCard.fresh(t0);
    expect(s.retrievability(card, t0), 0);
    card = s.review(card, g, t0);
    card = s.review(card, g, card.due);
    final r = s.retrievability(card, card.due);
    expect(r, inInclusiveRange(0, 1));
    expect(r, closeTo(0.9, 0.05)); // due when recall drops to the desired retention
  });

  test('fuzz stays inside the reference range and is reproducible', () {
    final s = reference(fuzz: true);
    var card = FsrsCard.fresh(t0);
    card = s.review(card, g, t0);
    card = s.review(card, g, card.due); // 2-day interval: no fuzz under 2.5 days
    final base = card;
    final lo = s.review(base, g, base.due, fuzz: 0).due.difference(base.due).inDays;
    final hi = s.review(base, g, base.due, fuzz: 0.999).due.difference(base.due).inDays;
    expect(lo, lessThan(11));
    expect(hi, greaterThan(11));
    expect(lo, greaterThanOrEqualTo(9));
    expect(hi, lessThanOrEqualTo(13));
    expect(s.review(base, g, base.due, fuzz: 0.5), s.review(base, g, base.due, fuzz: 0.5));
  });

  group('app scheduler (one 10-minute learning step)', () {
    final s = FsrsScheduler(enableFuzzing: false);

    test('Got it on a new word graduates it to a 2-day interval', () {
      final c = s.review(FsrsCard.fresh(t0), g, t0);
      expect(c.state, CardState.review);
      expect(c.due.difference(t0), const Duration(days: 2));
    });

    test('Study again keeps a new word in learning for 10 minutes; Got it then graduates it', () {
      var c = s.review(FsrsCard.fresh(t0), a, t0);
      expect(c.state, CardState.learning);
      expect(c.due.difference(t0), const Duration(minutes: 10));
      c = s.review(c, g, t0.add(const Duration(minutes: 1))); // re-shown in the same session
      expect(c.state, CardState.review);
      expect(c.due.isAfter(t0.add(const Duration(hours: 20))), isTrue);
    });

    test('a forgotten review card relearns for 10 minutes and counts a lapse', () {
      var c = s.review(FsrsCard.fresh(t0), g, t0);
      c = s.review(c, a, c.due);
      expect(c.state, CardState.relearning);
      expect(c.lapses, 1);
      expect(c.due.difference(c.lastReview!), const Duration(minutes: 10));
    });

    test('a damaged card (review without stability) starts over instead of crashing', () {
      final c = s.review(FsrsCard(state: CardState.review, step: null, due: t0), g, t0);
      expect(c.stability, closeTo(2.3065, 1e-9));
    });
  });

  test('json round trip', () {
    final s = reference();
    final c = s.review(FsrsCard.fresh(t0), a, t0);
    expect(FsrsCard.fromJson(c.toJson()), c);
    final fresh = FsrsCard.fresh(t0);
    expect(FsrsCard.fromJson(fresh.toJson()), fresh);
  });

  test('intervals round like Python: halves go to the even neighbour', () {
    expect([roundHalfEven(2.5), roundHalfEven(3.5), roundHalfEven(2.49), roundHalfEven(2.51), roundHalfEven(4.0)], [2, 4, 2, 3, 4]);
  });
}
