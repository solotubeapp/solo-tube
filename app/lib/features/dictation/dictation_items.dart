import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../models/models.dart';
import 'checker.dart';
import 'dictation_controller.dart';

/// One dictation sentence: a stretch of subtitle lines of a video, played from the
/// video itself.
class DictationItem {
  const DictationItem({
    required this.videoId,
    required this.videoTitle,
    required this.cue,
    required this.start,
    required this.end,
    required this.en,
    required this.tr,
    this.fromSavedWord = false,
  });

  final String videoId, videoTitle, en, tr;

  /// Index of the first subtitle line of the sentence.
  final int cue;
  final double start, end;

  /// The learner saved a word from this sentence.
  final bool fromSavedWord;

  /// Stable id, also used by the server (videoId:cue).
  String get key => '$videoId:$cue';

  DictationItem copyWith({String? videoTitle, bool? fromSavedWord}) => DictationItem(
    videoId: videoId,
    videoTitle: videoTitle ?? this.videoTitle,
    cue: cue,
    start: start,
    end: end,
    en: en,
    tr: tr,
    fromSavedWord: fromSavedWord ?? this.fromSavedWord,
  );
}

/// Sentence length limits: long enough to be worth typing, short enough to hold in
/// memory after one listen.
const minDictationWords = 4, maxDictationWords = 16;
const maxDictationSeconds = 9.0;

final _sentenceEnd = RegExp(r'''[.?!…]["”’')\]]*$''');
final _noise = RegExp(r'[\[\]♪♫()#@<>{}|*_=+]|https?:');

bool _startsSentence(String s) => RegExp(r'''^["“'‘(]?[A-Z0-9]''').hasMatch(s.trim());

/// Joins subtitle lines into whole sentences (subtitles cut long sentences into
/// lines) and keeps those of a good dictation length.
List<DictationItem> sentencesFromCues(String videoId, String title, List<Cue> cues) {
  final out = <DictationItem>[];
  var group = <Cue>[];
  var prevEnded = true;
  void reset() => group = <Cue>[];
  for (final c in cues) {
    final text = c.en.trim();
    if (text.isEmpty) {
      reset();
      prevEnded = true;
      continue;
    }
    if (group.isEmpty && !(prevEnded || _startsSentence(text))) {
      prevEnded = _sentenceEnd.hasMatch(text);
      continue; // starts mid-sentence
    }
    if (group.isNotEmpty && c.start - group.last.end > 1.5) {
      // A long pause: not one sentence. This line continues something we dropped.
      reset();
      if (!_startsSentence(text)) {
        prevEnded = _sentenceEnd.hasMatch(text);
        continue;
      }
    }
    group.add(c);
    final en = group.map((g) => g.en.trim()).join(' ');
    final ended = _sentenceEnd.hasMatch(text);
    prevEnded = ended;
    if (ended) {
      final item = _item(videoId, title, group, en);
      if (item != null) out.add(item);
      reset();
    } else if (wordCount(en) > maxDictationWords || group.last.end - group.first.start > maxDictationSeconds) {
      reset();
    }
  }
  return out;
}

DictationItem? _item(String videoId, String title, List<Cue> group, String en, {bool lenient = false}) {
  final words = wordCount(en);
  final dur = group.last.end - group.first.start;
  final minWords = lenient ? 3 : minDictationWords;
  if (words < minWords || words > maxDictationWords || dur > maxDictationSeconds || dur < 0.8 || _noise.hasMatch(en)) return null;
  return DictationItem(
    videoId: videoId,
    videoTitle: title,
    cue: group.first.index,
    start: group.first.start,
    end: group.last.end,
    en: en,
    tr: group.map((g) => g.tr.trim()).where((t) => t.isNotEmpty).join(' '),
  );
}

/// The sentence a saved word came from: the whole sentence around the line starting
/// at [at] when it has a good length, else that line alone.
DictationItem? sentenceAt(String videoId, String title, List<Cue> cues, double at) {
  if (cues.isEmpty) return null;
  var idx = -1;
  var best = double.infinity;
  for (var i = 0; i < cues.length; i++) {
    final d = (cues[i].start - at).abs();
    if (d < best) {
      best = d;
      idx = i;
    }
  }
  if (idx < 0 || best > 1.0) return null;
  for (final s in sentencesFromCues(videoId, title, cues)) {
    final first = cues.indexWhere((c) => c.index == s.cue);
    if (first <= idx && s.end >= cues[idx].end - 0.01) return s.copyWith(fromSavedWord: true);
  }
  return _item(videoId, title, [cues[idx]], cues[idx].en.trim(), lenient: true)?.copyWith(fromSavedWord: true);
}

/// Orders the day's sentences: sentences of saved words first, then the others
/// alternating between videos, each part shuffled with [seed] (stable for a day, so
/// leaving and coming back keeps the order). Sentences done recently go last.
List<DictationItem> orderDictation({
  required List<DictationItem> saved,
  required List<DictationItem> others,
  required Set<String> recent,
  required int seed,
  int max = 40,
}) {
  final rnd = Random(seed);
  final seen = <String>{};
  List<DictationItem> uniq(Iterable<DictationItem> l) => [
    for (final i in l)
      if (seen.add(i.key)) i,
  ];
  final first = uniq(saved)..shuffle(rnd);
  final byVideo = <String, List<DictationItem>>{};
  for (final i in uniq(others)) {
    byVideo.putIfAbsent(i.videoId, () => []).add(i);
  }
  final lists = [for (final l in byVideo.values) l..shuffle(rnd)];
  final mixed = <DictationItem>[];
  for (var round = 0; lists.any((l) => round < l.length); round++) {
    for (final l in lists) {
      if (round < l.length) mixed.add(l[round]);
    }
  }
  final all = [...first, ...mixed];
  final fresh = all.where((i) => !recent.contains(i.key));
  final old = all.where((i) => recent.contains(i.key));
  return [...fresh, ...old].take(max).toList();
}

/// How many videos sentences are taken from at most.
const _maxVideos = 6;

/// The sentences for a dictation session: from the learner's saved words and
/// recently watched videos, or from one video when [videoId] is given.
final dictationItemsProvider = FutureProvider.autoDispose.family<List<DictationItem>, String?>((ref, videoId) async {
  final repo = ref.read(repositoryProvider);
  final lang = ref.read(profileProvider).nativeLang;
  final saved = ref.read(savedWordsProvider);
  final recent = ref.read(dictationQuotaProvider.notifier).recentKeys;
  final now = ref.read(dictationClockProvider)();

  final titles = <String, String>{};
  final ids = <String>[];
  if (videoId != null) {
    ids.add(videoId);
  } else {
    for (final w in saved) {
      if (w.videoId.isNotEmpty && !ids.contains(w.videoId)) ids.add(w.videoId);
    }
    try {
      for (final v in await repo.dictationSources()) {
        titles[v.id] = v.title;
        if (!ids.contains(v.id)) ids.add(v.id);
      }
    } catch (_) {
      // Offline: saved words alone.
    }
  }
  final use = ids.take(_maxVideos).toList();
  final subs = await Future.wait([for (final id in use) repo.subtitles(id, lang).then<List<Cue>?>((c) => c).catchError((Object _) => null)]);
  await Future.wait([
    for (final id in use)
      if (!titles.containsKey(id)) repo.video(id).then((d) => titles[id] = d.card.title).catchError((Object _) => ''),
  ]);
  final savedItems = <DictationItem>[];
  final others = <DictationItem>[];
  for (var i = 0; i < use.length; i++) {
    final cues = subs[i];
    if (cues == null || cues.isEmpty) continue;
    final id = use[i];
    final title = titles[id] ?? '';
    for (final w in saved.where((w) => w.videoId == id)) {
      final s = sentenceAt(id, title, cues, w.at);
      if (s != null) savedItems.add(s);
    }
    others.addAll(sentencesFromCues(id, title, cues));
  }
  final seed = now.year * 10000 + now.month * 100 + now.day + (videoId?.hashCode ?? 0);
  return orderDictation(saved: savedItems, others: others, recent: recent, seed: seed);
});
