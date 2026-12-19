import 'fsrs.dart';
import 'models.dart';

/// Wave 2 learner state that is synced with the server: saved words with their
/// flashcards, and streak days.

/// One saved word as the server sends it (a tombstone when [deleted]).
class RemoteWord {
  const RemoteWord({required this.lemma, required this.deleted, required this.word, required this.rev});
  final String lemma;
  final bool deleted;
  final SavedWord word;
  final int rev;

  factory RemoteWord.fromJson(Map<String, dynamic> j) {
    final lemma = j['lemma'] as String? ?? '';
    final entry = (j['entry'] as Map?)?.cast<String, dynamic>() ?? const {};
    return RemoteWord(
      lemma: lemma,
      deleted: j['deleted'] == true,
      rev: (j['rev'] as num?)?.toInt() ?? 0,
      word: SavedWord(
        word: j['word'] as String? ?? lemma,
        entry: DictEntry.fromJson({...entry, if ((entry['lemma'] as String? ?? '').isEmpty) 'lemma': lemma}),
        sentence: j['sentence'] as String? ?? '',
        videoId: j['video_id'] as String? ?? '',
        at: (j['at'] as num?)?.toDouble() ?? 0,
        savedAt: DateTime.tryParse(j['saved_at'] as String? ?? '')?.toUtc() ?? DateTime.now().toUtc(),
        card: j['card'] is Map ? FsrsCard.fromJson((j['card'] as Map).cast<String, dynamic>()) : null,
      ),
    );
  }
}

/// Words changed since a cursor.
class WordsDelta {
  const WordsDelta({required this.items, required this.cursor, required this.hasMore, this.limit, this.count});
  final List<RemoteWord> items;
  final String cursor;
  final bool hasMore;

  /// The account's saved-word cap, null for Premium.
  final int? limit;

  /// How many words the account keeps on the server (null if not said).
  final int? count;

  factory WordsDelta.fromJson(Map<String, dynamic> j) => WordsDelta(
    items: [for (final i in (j['items'] as List? ?? const [])) RemoteWord.fromJson((i as Map).cast<String, dynamic>())],
    cursor: '${j['cursor'] ?? '0'}',
    hasMore: j['has_more'] == true,
    limit: (j['limit'] as num?)?.toInt(),
    count: (j['count'] as num?)?.toInt(),
  );
}

/// The server refused a new word: the Free list is full.
class WordLimitException implements Exception {
  const WordLimitException();
  @override
  String toString() => 'saved word limit reached';
}

/// A day's activity totals, as reported to the server.
class ActivityTotals {
  const ActivityTotals({this.watchSec = 0, this.reviews = 0, this.dictation = 0});
  final int watchSec, reviews, dictation;

  /// Watched a minute of video, reviewed a flashcard or wrote a dictation sentence.
  bool get active => watchSec >= 60 || reviews >= 1 || dictation >= 1;

  ActivityTotals add({int watchSec = 0, int reviews = 0, int dictation = 0}) =>
      ActivityTotals(watchSec: this.watchSec + watchSec, reviews: this.reviews + reviews, dictation: this.dictation + dictation);

  factory ActivityTotals.fromJson(List<dynamic> j) =>
      ActivityTotals(watchSec: (j[0] as num).toInt(), reviews: (j[1] as num).toInt(), dictation: (j[2] as num).toInt());

  List<int> toJson() => [watchSec, reviews, dictation];
}

/// The server's view of the streak.
class StreakSnapshot {
  const StreakSnapshot({required this.current, required this.best, required this.days});
  final int current, best;
  final List<String> days; // active days, YYYY-MM-DD

  factory StreakSnapshot.fromJson(Map<String, dynamic> j) => StreakSnapshot(
    current: (j['current'] as num?)?.toInt() ?? 0,
    best: (j['best'] as num?)?.toInt() ?? 0,
    days: [for (final d in (j['days'] as List? ?? const [])) '$d'],
  );
}
