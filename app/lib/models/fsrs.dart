import 'dart:math' as math;

/// FSRS-6 spaced repetition (Free Spaced Repetition Scheduler), ported from the
/// open-spaced-repetition reference implementation (py-fsrs 6, 21 parameters) so
/// flashcard reviews are scheduled on the device and work offline. The server only
/// stores and clamps what this computes.

enum CardState {
  learning(1),
  review(2),
  relearning(3);

  const CardState(this.code);
  final int code;

  static CardState of(int code) => values.firstWhere((s) => s.code == code, orElse: () => learning);
}

/// The app uses two answers: "Study again" = [again], "Got it" = [good].
enum Rating {
  again(1),
  hard(2),
  good(3),
  easy(4);

  const Rating(this.value);
  final int value;

  static Rating of(int v) => values.firstWhere((r) => r.value == v, orElse: () => good);
}

/// Scheduling state of one flashcard. Times are UTC.
class FsrsCard {
  const FsrsCard({
    this.state = CardState.learning,
    this.step = 0,
    this.stability,
    this.difficulty,
    required this.due,
    this.lastReview,
    this.reps = 0,
    this.lapses = 0,
  });

  /// A card that has never been reviewed: due right away.
  factory FsrsCard.fresh(DateTime now) => FsrsCard(due: now.toUtc());

  final CardState state;
  final int? step;
  final double? stability, difficulty;
  final DateTime due;
  final DateTime? lastReview;
  final int reps, lapses;

  bool get isNew => lastReview == null;

  FsrsCard copyWith({
    CardState? state,
    int? Function()? step,
    double? stability,
    double? difficulty,
    DateTime? due,
    DateTime? lastReview,
    int? reps,
    int? lapses,
  }) => FsrsCard(
    state: state ?? this.state,
    step: step != null ? step() : this.step,
    stability: stability ?? this.stability,
    difficulty: difficulty ?? this.difficulty,
    due: due ?? this.due,
    lastReview: lastReview ?? this.lastReview,
    reps: reps ?? this.reps,
    lapses: lapses ?? this.lapses,
  );

  factory FsrsCard.fromJson(Map<String, dynamic> j) => FsrsCard(
    state: CardState.of((j['state'] as num?)?.toInt() ?? 1),
    step: (j['step'] as num?)?.toInt(),
    stability: (j['stability'] as num?)?.toDouble(),
    difficulty: (j['difficulty'] as num?)?.toDouble(),
    due: DateTime.tryParse(j['due'] as String? ?? '')?.toUtc() ?? DateTime.now().toUtc(),
    lastReview: DateTime.tryParse(j['last_review'] as String? ?? '')?.toUtc(),
    reps: (j['reps'] as num?)?.toInt() ?? 0,
    lapses: (j['lapses'] as num?)?.toInt() ?? 0,
  );

  Map<String, dynamic> toJson() => {
    'state': state.code,
    'step': step,
    'stability': stability,
    'difficulty': difficulty,
    'due': due.toUtc().toIso8601String(),
    'last_review': lastReview?.toUtc().toIso8601String(),
    'reps': reps,
    'lapses': lapses,
  };

  @override
  bool operator ==(Object other) =>
      other is FsrsCard &&
      other.state == state &&
      other.step == step &&
      other.stability == stability &&
      other.difficulty == difficulty &&
      other.due == due &&
      other.lastReview == lastReview &&
      other.reps == reps &&
      other.lapses == lapses;

  @override
  int get hashCode => Object.hash(state, step, stability, difficulty, due, lastReview, reps, lapses);
}

/// FSRS-6 default parameters (w0..w20).
const fsrsDefaultParameters = <double>[
  0.212, 1.2931, 2.3065, 8.2956, 6.4133, 0.8334, 3.0194, 0.001, 1.8722, 0.1666, 0.796, //
  1.4835, 0.0614, 0.2629, 1.6483, 0.6014, 1.8729, 0.5425, 0.0912, 0.0658, 0.1542,
];

const _stabilityMin = 0.001;
const _minDifficulty = 1.0;
const _maxDifficulty = 10.0;

class FsrsScheduler {
  FsrsScheduler({
    this.parameters = fsrsDefaultParameters,
    this.desiredRetention = 0.9,
    this.learningSteps = const [Duration(minutes: 10)],
    this.relearningSteps = const [Duration(minutes: 10)],
    this.maximumInterval = 36500,
    this.enableFuzzing = true,
  }) : assert(parameters.length == 21),
       _decay = -parameters[20],
       _factor = math.pow(0.9, 1 / -parameters[20]).toDouble() - 1;

  /// The app's scheduler. One 10-minute learning step: a word the learner fails comes
  /// back later in the same session (the session re-queues it) instead of graduating;
  /// a word they get right on first sight graduates to a 2-day interval.
  static final app = FsrsScheduler();

  final List<double> parameters;
  final double desiredRetention;
  final List<Duration> learningSteps, relearningSteps;
  final int maximumInterval;
  final bool enableFuzzing;
  final double _decay, _factor;

  List<double> get _w => parameters;

  /// Probability of recall at [now].
  double retrievability(FsrsCard card, DateTime now) {
    if (card.lastReview == null || card.stability == null) return 0;
    final elapsed = math.max(0, _days(now.toUtc().difference(card.lastReview!)));
    return math.pow(1 + _factor * elapsed / card.stability!, _decay).toDouble();
  }

  /// Applies [rating] at [now]. [fuzz] in [0, 1) picks the interval inside the fuzz
  /// range (random when omitted); pass a fixed value for reproducible results.
  FsrsCard review(FsrsCard card, Rating rating, DateTime now, {double? fuzz}) {
    now = now.toUtc();
    if (card.state != CardState.learning && (card.stability == null || card.difficulty == null)) {
      card = FsrsCard(due: card.due, reps: card.reps, lapses: card.lapses); // damaged state: start over
    }
    final daysSince = card.lastReview == null ? null : _days(now.difference(card.lastReview!));
    var state = card.state;
    int? step = card.step;
    double s, d;
    Duration interval;
    var lapses = card.lapses;

    switch (card.state) {
      case CardState.learning:
      case CardState.relearning:
        final steps = card.state == CardState.learning ? learningSteps : relearningSteps;
        step ??= 0;
        if (card.stability == null || card.difficulty == null) {
          s = _initialStability(rating);
          d = _clampD(_initialDifficulty(rating));
        } else if (daysSince != null && daysSince < 1) {
          s = _shortTermStability(card.stability!, rating);
          d = _nextDifficulty(card.difficulty!, rating);
        } else {
          s = _nextStability(card.difficulty!, card.stability!, retrievability(card, now), rating);
          d = _nextDifficulty(card.difficulty!, rating);
        }
        if (steps.isEmpty || (step >= steps.length && rating != Rating.again)) {
          state = CardState.review;
          step = null;
          interval = Duration(days: _nextInterval(s));
        } else {
          switch (rating) {
            case Rating.again:
              step = 0;
              interval = steps[0];
            case Rating.hard:
              if (step == 0 && steps.length == 1) {
                interval = steps[0] * 1.5;
              } else if (step == 0) {
                interval = (steps[0] + steps[1]) ~/ 2;
              } else {
                interval = steps[step];
              }
            case Rating.good:
              if (step + 1 == steps.length) {
                state = CardState.review;
                step = null;
                interval = Duration(days: _nextInterval(s));
              } else {
                step += 1;
                interval = steps[step];
              }
            case Rating.easy:
              state = CardState.review;
              step = null;
              interval = Duration(days: _nextInterval(s));
          }
        }
      case CardState.review:
        final s0 = card.stability!, d0 = card.difficulty!;
        s = daysSince != null && daysSince < 1 ? _shortTermStability(s0, rating) : _nextStability(d0, s0, retrievability(card, now), rating);
        d = _nextDifficulty(d0, rating);
        if (rating == Rating.again && relearningSteps.isNotEmpty) {
          state = CardState.relearning;
          step = 0;
          interval = relearningSteps[0];
          lapses += 1;
        } else {
          if (rating == Rating.again) lapses += 1;
          interval = Duration(days: _nextInterval(s));
        }
    }

    if (enableFuzzing && state == CardState.review) interval = _fuzzed(interval, fuzz ?? math.Random().nextDouble());
    return FsrsCard(state: state, step: step, stability: s, difficulty: d, due: now.add(interval), lastReview: now, reps: card.reps + 1, lapses: lapses);
  }

  /// Whole days, like Python's timedelta.days (floor).
  static int _days(Duration d) => (d.inMicroseconds / Duration.microsecondsPerDay).floor();

  double _clampD(double d) => d.clamp(_minDifficulty, _maxDifficulty).toDouble();
  double _clampS(double s) => math.max(s, _stabilityMin);

  double _initialStability(Rating r) => _clampS(_w[r.value - 1]);

  double _initialDifficulty(Rating r) => _w[4] - math.exp(_w[5] * (r.value - 1)) + 1;

  int _nextInterval(double stability) {
    final ivl = stability / _factor * (math.pow(desiredRetention, 1 / _decay) - 1);
    return roundHalfEven(ivl).clamp(1, maximumInterval);
  }

  double _shortTermStability(double s, Rating r) {
    var inc = math.exp(_w[17] * (r.value - 3 + _w[18])) * math.pow(s, -_w[19]);
    if (r != Rating.again) inc = math.max(inc, 1.0);
    return _clampS(s * inc);
  }

  double _nextDifficulty(double d, Rating r) {
    final delta = -(_w[6] * (r.value - 3));
    final damped = d + (10.0 - d) * delta / 9.0;
    return _clampD(_w[7] * _initialDifficulty(Rating.easy) + (1 - _w[7]) * damped);
  }

  double _nextStability(double d, double s, double r, Rating rating) {
    final next = rating == Rating.again ? _forgetStability(d, s, r) : _recallStability(d, s, r, rating);
    return _clampS(next);
  }

  double _forgetStability(double d, double s, double r) {
    final longTerm = _w[11] * math.pow(d, -_w[12]) * (math.pow(s + 1, _w[13]) - 1) * math.exp((1 - r) * _w[14]);
    final shortTerm = s / math.exp(_w[17] * _w[18]);
    return math.min(longTerm, shortTerm);
  }

  double _recallStability(double d, double s, double r, Rating rating) {
    final hard = rating == Rating.hard ? _w[15] : 1.0;
    final easy = rating == Rating.easy ? _w[16] : 1.0;
    return s * (1 + math.exp(_w[8]) * (11 - d) * math.pow(s, -_w[9]) * (math.exp((1 - r) * _w[10]) - 1) * hard * easy);
  }

  static const _fuzzRanges = [(2.5, 7.0, 0.15), (7.0, 20.0, 0.1), (20.0, double.infinity, 0.05)];

  Duration _fuzzed(Duration interval, double rnd) {
    final days = interval.inDays;
    if (days < 2.5) return interval;
    var delta = 1.0;
    for (final (start, end, factor) in _fuzzRanges) {
      delta += factor * math.max(math.min(days.toDouble(), end) - start, 0.0);
    }
    var minIvl = math.max(2, roundHalfEven(days - delta));
    final maxIvl = math.min(roundHalfEven(days + delta), maximumInterval);
    minIvl = math.min(minIvl, maxIvl);
    final fuzzed = math.min((rnd * (maxIvl - minIvl + 1) + minIvl).floor(), maximumInterval);
    return Duration(days: fuzzed);
  }
}

/// Python's round() (py-fsrs rounds intervals with it): halves go to the even neighbour.
int roundHalfEven(double x) {
  final f = x.floorToDouble();
  final diff = x - f;
  if (diff > 0.5) return f.toInt() + 1;
  if (diff < 0.5) return f.toInt();
  return f.toInt().isEven ? f.toInt() : f.toInt() + 1;
}
