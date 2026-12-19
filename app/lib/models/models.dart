import 'fsrs.dart';
import 'level.dart';

double _d(Object? v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
int _i(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;

class Topic {
  const Topic(this.id, this.slug, this.name);
  final int id;
  final String slug, name;

  /// The topics offered today, in display order. Ids match the server's and are never
  /// reused: 7 ("TV Shows") was retired (backend migration 00016) and is left out.
  static const all = <Topic>[
    Topic(1, 'business', 'Business & Startup'),
    Topic(2, 'tech', 'Tech & AI'),
    Topic(3, 'science', 'Science & Explained'),
    Topic(4, 'daily', 'Daily Life & Vlog'),
    Topic(5, 'travel', 'Travel'),
    Topic(6, 'food', 'Food & Cooking'),
    Topic(8, 'movies', 'Movie Reviews'),
    Topic(9, 'history', 'History'),
    Topic(10, 'fun', 'Entertainment'),
  ];

  /// The fewest topics a learner picks (onboarding and Settings); the server asks the same.
  static const minPicked = 3;

  /// Whether [id] is a topic offered today (a retired or unknown id is not).
  static bool isActive(int id) => all.any((t) => t.id == id);

  /// [ids] without retired or unknown topics and repeats, order kept: a choice saved
  /// before a topic was retired still loads.
  static List<int> activeOnly(Iterable<int> ids) {
    final seen = <int>{};
    return [
      for (final id in ids)
        if (isActive(id) && seen.add(id)) id,
    ];
  }

  /// The topic's name, or '' for a retired or unknown id (callers then leave it out).
  static String nameOf(int id) => all.firstWhere((t) => t.id == id, orElse: () => const Topic(0, '', '')).name;
}

class ChannelRef {
  const ChannelRef({required this.id, required this.title, required this.thumbnailUrl});
  final String id, title, thumbnailUrl;

  factory ChannelRef.fromJson(Map<String, dynamic> j) =>
      ChannelRef(id: j['id'] as String? ?? '', title: j['title'] as String? ?? '', thumbnailUrl: j['thumbnail_url'] as String? ?? '');

  Map<String, dynamic> toJson() => {'id': id, 'title': title, 'thumbnail_url': thumbnailUrl};
}

class VideoCard {
  const VideoCard({
    required this.id,
    required this.title,
    required this.thumbnailUrl,
    required this.durationSec,
    required this.publishedAt,
    required this.level,
    required this.topicIds,
    required this.channel,
    this.positionSec = 0,
    this.completed = false,
  });

  final String id, title, thumbnailUrl;
  final int durationSec;
  final DateTime? publishedAt;
  final double level;
  final List<int> topicIds;
  final ChannelRef channel;
  final double positionSec;
  final bool completed;

  String get cefr => cefrOf(level);

  /// The strongest topic still offered ('' when none: a video only tagged with a retired topic).
  String get topicName => topicIds.map(Topic.nameOf).firstWhere((n) => n.isNotEmpty, orElse: () => '');

  factory VideoCard.fromJson(Map<String, dynamic> j) => VideoCard(
    id: j['id'] as String,
    title: j['title'] as String? ?? '',
    thumbnailUrl: j['thumbnail_url'] as String? ?? '',
    durationSec: _i(j['duration_sec']),
    publishedAt: DateTime.tryParse(j['published_at'] as String? ?? ''),
    level: _d(j['level'] ?? 5),
    topicIds: [for (final t in (j['topic_ids'] as List? ?? const [])) _i(t)],
    channel: ChannelRef.fromJson((j['channel'] as Map?)?.cast<String, dynamic>() ?? const {}),
    positionSec: _d(j['position_sec']),
    completed: j['completed'] == true,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'thumbnail_url': thumbnailUrl,
    'duration_sec': durationSec,
    'published_at': publishedAt?.toIso8601String(),
    'level': level,
    'topic_ids': topicIds,
    'channel': channel.toJson(),
    'position_sec': positionSec,
    'completed': completed,
  };

  VideoCard withProgress(double pos, bool done) => VideoCard(
    id: id,
    title: title,
    thumbnailUrl: thumbnailUrl,
    durationSec: durationSec,
    publishedAt: publishedAt,
    level: level,
    topicIds: topicIds,
    channel: channel,
    positionSec: pos,
    completed: done,
  );
}

class VideoDetail {
  const VideoDetail({required this.card, required this.description, required this.following});
  final VideoCard card;
  final String description;
  final bool following;

  factory VideoDetail.fromJson(Map<String, dynamic> j) =>
      VideoDetail(card: VideoCard.fromJson(j), description: j['description'] as String? ?? '', following: j['following'] == true);
}

/// One bilingual subtitle line.
class Cue {
  const Cue({required this.index, required this.start, required this.end, required this.en, required this.tr});
  final int index;
  final double start, end;
  final String en, tr;

  factory Cue.fromJson(Map<String, dynamic> j) =>
      Cue(index: _i(j['i']), start: _d(j['s']), end: _d(j['e']), en: j['en'] as String? ?? '', tr: j['tr'] as String? ?? '');
}

class DictEntry {
  const DictEntry({
    required this.lemma,
    required this.ipaUs,
    required this.ipaUk,
    required this.pos,
    required this.meaning,
    required this.definition,
    required this.tip,
    this.audioUs = '',
    this.audioUk = '',
    // Wave 2 · pronunciation audio: slow takes of the US/UK recordings.
    this.audioUsSlow = '',
    this.audioUkSlow = '',
  });

  final String lemma, ipaUs, ipaUk, pos, meaning, definition, tip, audioUs, audioUk;
  // Wave 2 · pronunciation audio.
  final String audioUsSlow, audioUkSlow;

  factory DictEntry.fromJson(Map<String, dynamic> j) => DictEntry(
    lemma: j['lemma'] as String? ?? '',
    ipaUs: j['ipa_us'] as String? ?? '',
    ipaUk: j['ipa_uk'] as String? ?? '',
    pos: j['pos'] as String? ?? '',
    meaning: j['meaning'] as String? ?? '',
    definition: j['definition'] as String? ?? '',
    tip: j['tip'] as String? ?? '',
    audioUs: j['audio_us'] as String? ?? '',
    audioUk: j['audio_uk'] as String? ?? '',
    // Wave 2 · pronunciation audio: older payloads carry no slow keys; the
    // recordings follow the naming convention us.mp3 -> us-slow.mp3.
    audioUsSlow: j['audio_us_slow'] as String? ?? slowAudioUrl(j['audio_us'] as String? ?? ''),
    audioUkSlow: j['audio_uk_slow'] as String? ?? slowAudioUrl(j['audio_uk'] as String? ?? ''),
  );

  Map<String, dynamic> toJson() => {
    'lemma': lemma,
    'ipa_us': ipaUs,
    'ipa_uk': ipaUk,
    'pos': pos,
    'meaning': meaning,
    'definition': definition,
    'tip': tip,
    'audio_us': audioUs,
    'audio_uk': audioUk,
    // Wave 2 · pronunciation audio.
    if (audioUsSlow.isNotEmpty) 'audio_us_slow': audioUsSlow,
    if (audioUkSlow.isNotEmpty) 'audio_uk_slow': audioUkSlow,
  };
}

// Wave 2 · pronunciation audio --------------------------------------------------

/// The slow take of a word recording, by the naming convention shared with the
/// backend (`.../us.mp3` -> `.../us-slow.mp3`; query and fragment kept). Empty
/// for anything that isn't an .mp3 recording.
String slowAudioUrl(String url) {
  if (url.isEmpty) return '';
  final cut = url.indexOf(RegExp(r'[?#]'));
  final path = cut < 0 ? url : url.substring(0, cut);
  final rest = cut < 0 ? '' : url.substring(cut);
  if (!path.endsWith('.mp3') || path.endsWith('-slow.mp3')) return '';
  return '${path.substring(0, path.length - 4)}-slow.mp3$rest';
}

class UserProfile {
  const UserProfile({
    required this.id,
    required this.isAnonymous,
    required this.nativeLang,
    required this.level,
    required this.topics,
    required this.onboarded,
    this.email,
    this.displayName = '',
  });

  final String id;
  final bool isAnonymous;
  final String nativeLang;
  final double level;
  final List<int> topics;
  final bool onboarded;
  final String? email;
  final String displayName;

  factory UserProfile.fromJson(Map<String, dynamic> j) => UserProfile(
    id: j['id'] as String? ?? '',
    isAnonymous: j['is_anonymous'] == true,
    nativeLang: j['native_lang'] as String? ?? 'vi',
    level: _d(j['level'] ?? 5),
    topics: [for (final t in (j['topics'] as List? ?? const [])) _i(t)],
    onboarded: j['onboarded_at'] != null,
    email: j['email'] as String?,
    displayName: j['display_name'] as String? ?? '',
  );
}

/// A page of a feed.
class FeedPage {
  const FeedPage(this.items, this.nextCursor);
  final List<VideoCard> items;
  final String? nextCursor;
}

/// A word the learner saved, with the sentence it came from and (wave 2) its FSRS
/// flashcard state.
class SavedWord {
  const SavedWord({required this.word, required this.entry, required this.sentence, required this.videoId, required this.at, required this.savedAt, this.card});
  final String word;
  final DictEntry entry;
  final String sentence, videoId;
  final double at;
  final DateTime savedAt;

  /// Null until first reviewed or synced: [flashcard] is then a new card due at once.
  final FsrsCard? card;

  /// Identity of a saved word (the server keys words by lemma too).
  String get key => entry.lemma.toLowerCase();
  FsrsCard get flashcard => card ?? FsrsCard.fresh(savedAt);

  SavedWord withCard(FsrsCard c) => SavedWord(word: word, entry: entry, sentence: sentence, videoId: videoId, at: at, savedAt: savedAt, card: c);

  factory SavedWord.fromJson(Map<String, dynamic> j) => SavedWord(
    word: j['word'] as String? ?? '',
    entry: DictEntry.fromJson((j['entry'] as Map).cast<String, dynamic>()),
    sentence: j['sentence'] as String? ?? '',
    videoId: j['video_id'] as String? ?? '',
    at: _d(j['at']),
    savedAt: DateTime.tryParse(j['saved_at'] as String? ?? '') ?? DateTime.now(),
    card: j['card'] is Map ? FsrsCard.fromJson((j['card'] as Map).cast<String, dynamic>()) : null,
  );

  Map<String, dynamic> toJson() => {
    'word': word,
    'entry': entry.toJson(),
    'sentence': sentence,
    'video_id': videoId,
    'at': at,
    'saved_at': savedAt.toUtc().toIso8601String(),
    if (card != null) 'card': card!.toJson(),
  };
}
