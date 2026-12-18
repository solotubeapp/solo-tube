// Models for dictation and AI explain (wave 2).

int _i(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;
double _d(Object? v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
String _s(Object? v) => v is String ? v : '';
List<String> _strings(Object? v) => [for (final x in (v as List? ?? const [])) '$x'];

// ---------------------------------------------------------------- dictation

/// The learner's dictation count for one local day, as the server knows it.
class DictationDay {
  const DictationDay({required this.day, required this.used, required this.limit, required this.premium});
  final String day;
  final int used;

  /// 0 = unlimited (Premium).
  final int limit;
  final bool premium;

  factory DictationDay.fromJson(Map<String, dynamic> j) =>
      DictationDay(day: _s(j['day']), used: _i(j['used']), limit: _i(j['limit']), premium: j['premium'] == true);
}

/// The server refused a dictation sentence: today's Free sentences are used up.
class DictationLimitException implements Exception {
  const DictationLimitException(this.day);
  final DictationDay day;
}

// ---------------------------------------------------------------- AI explain

class ExplainExample {
  const ExplainExample({required this.en, required this.tr});
  final String en, tr;

  factory ExplainExample.fromJson(Map<String, dynamic> j) => ExplainExample(en: _s(j['en']), tr: _s(j['tr']));
}

/// One thing worth explaining in the sentence (a word, phrasal verb, idiom, structure or nuance).
class ExplainPoint {
  const ExplainPoint({required this.term, required this.kind, required this.explain, this.example});
  final String term, kind, explain;
  final ExplainExample? example;

  factory ExplainPoint.fromJson(Map<String, dynamic> j) => ExplainPoint(
    term: _s(j['term']),
    kind: _s(j['kind']),
    explain: _s(j['explain']),
    example: j['example'] is Map && _s((j['example'] as Map)['en']).isNotEmpty ? ExplainExample.fromJson((j['example'] as Map).cast<String, dynamic>()) : null,
  );
}

/// The first explanation of a sentence (shared by every learner).
class ExplainAnswer {
  const ExplainAnswer({required this.meaning, required this.points, required this.tip, required this.suggestions});
  final String meaning, tip;
  final List<ExplainPoint> points;
  final List<String> suggestions;

  factory ExplainAnswer.fromJson(Map<String, dynamic> j) => ExplainAnswer(
    meaning: _s(j['meaning']),
    tip: _s(j['tip']),
    points: [for (final p in (j['points'] as List? ?? const [])) ExplainPoint.fromJson((p as Map).cast<String, dynamic>())],
    suggestions: _strings(j['suggestions']),
  );
}

/// The answer to one follow-up question.
class ExplainFollowup {
  const ExplainFollowup({required this.question, required this.answer, required this.examples, required this.suggestions});
  final String question, answer;
  final List<ExplainExample> examples;
  final List<String> suggestions;

  factory ExplainFollowup.fromJson(Map<String, dynamic> j) {
    final a = (j['answer'] as Map?)?.cast<String, dynamic>() ?? const {};
    return ExplainFollowup(
      question: _s(j['q']),
      answer: _s(a['answer']),
      examples: [for (final x in (a['examples'] as List? ?? const [])) ExplainExample.fromJson((x as Map).cast<String, dynamic>())],
      suggestions: _strings(a['suggestions']),
    );
  }
}

/// How many AI explain uses the learner has (Free: lifetime per account).
class ExplainQuota {
  const ExplainQuota({required this.premium, required this.freeLimit, required this.freeUsed});
  final bool premium;
  final int freeLimit, freeUsed;

  int get freeLeft => (freeLimit - freeUsed).clamp(0, freeLimit);

  factory ExplainQuota.fromJson(Map<String, dynamic> j) =>
      ExplainQuota(premium: j['premium'] == true, freeLimit: _i(j['free_limit']), freeUsed: _i(j['free_used']));
}

/// A learner's explanation session of one sentence, with its follow-ups.
class ExplainResult {
  const ExplainResult({
    required this.id,
    required this.videoId,
    required this.cue,
    required this.sentence,
    required this.translation,
    required this.answer,
    required this.followups,
    required this.followupsLeft,
    required this.quota,
    this.followupsSupported = true,
    this.focus = '',
  });

  final String id, videoId, sentence, translation;

  /// The word [answer] is about ('' = the whole sentence). One session (one Free use)
  /// covers every word of its sentence.
  final String focus;
  final int cue;
  final ExplainAnswer answer;
  final List<ExplainFollowup> followups;
  final int followupsLeft;
  final ExplainQuota quota;

  /// False in the static preview: follow-ups need the full app.
  final bool followupsSupported;

  factory ExplainResult.fromJson(Map<String, dynamic> j) => ExplainResult(
    id: _s(j['id']),
    videoId: _s(j['video_id']),
    cue: _i(j['cue']),
    sentence: _s(j['sentence']),
    translation: _s(j['translation']),
    answer: ExplainAnswer.fromJson((j['answer'] as Map?)?.cast<String, dynamic>() ?? const {}),
    followups: [for (final f in (j['followups'] as List? ?? const [])) ExplainFollowup.fromJson((f as Map).cast<String, dynamic>())],
    followupsLeft: _i(j['followups_left']),
    quota: ExplainQuota.fromJson((j['quota'] as Map?)?.cast<String, dynamic>() ?? const {}),
    focus: _s(j['focus']),
  );
}

/// Why an AI explain request did not produce an answer.
enum ExplainFailure {
  /// Guests must sign in first.
  signInRequired,

  /// The Free lifetime uses are used up.
  limit,

  /// This sentence has no follow-up questions left.
  followupLimit,

  /// Premium's hidden daily cap.
  dailyCap,

  /// No such line (or the static preview has no answer for it).
  notFound,

  /// Works only in the full app (static preview).
  fullAppOnly,

  /// The model or the server is busy.
  unavailable,

  /// No connection.
  network,
}

class ExplainException implements Exception {
  const ExplainException(this.failure);
  final ExplainFailure failure;

  @override
  String toString() => 'ExplainException($failure)';
}

/// A line of a static preview explain file (`data/explain/<videoId>.<lang>.json`).
class StaticExplainItem {
  const StaticExplainItem({required this.cue, required this.start, required this.en, required this.answer});
  final int cue;
  final double start;
  final String en;
  final ExplainAnswer answer;

  factory StaticExplainItem.fromJson(Map<String, dynamic> j) => StaticExplainItem(
    cue: _i(j['i']),
    start: _d(j['s']),
    en: _s(j['en']),
    answer: ExplainAnswer.fromJson((j['answer'] as Map?)?.cast<String, dynamic>() ?? const {}),
  );
}
