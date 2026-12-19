import 'dart:math' as math;

import 'basic_words.dart';

/// "Words you'll hear often here" for the static preview: the same counting and
/// ranking as the API (backend migration 00008 video_lemmas_refresh and
/// internal/vocab). Keep the two in step.

/// Tier of a lemma: 1 basic (never shown), 2 everyday (below level 5 only), 3 other.
int vocabTierOf(String lemma) => basicTier1.contains(lemma)
    ? 1
    : basicTier2.contains(lemma)
    ? 2
    : 3;

/// The learner level (1..10) from which everyday (tier 2) words are left out.
const vocabCommonFromLevel = 5;

/// How many ranked words a channel keeps.
const vocabMaxCandidates = 60;

final _token = RegExp(r"[A-Za-z]+(?:'[A-Za-z]+)*");
final _capital = RegExp('^[A-Z]');
final _titleCase = RegExp('^[A-Z][a-z]');
final _sentenceEnd = RegExp(r'[.!?\n]');

/// How often each lemma occurs in [text]: curly apostrophes folded, contractions and
/// words under 3 letters left out; a word maps to its dictionary form through [forms]
/// (lower-case form -> lemma) when known, otherwise to its lower-case form, or to a
/// capitalised form when every occurrence is capitalised (a name, left out later).
///
/// A word that is capitalised inside sentences more often than it is written in
/// lower case is a name or a brand even when the dictionary knows the common word
/// ("Apple" on a tech channel is the company, not quả táo): it is counted as a name
/// too (QA round 4 #7). Sentence starts (the text's start, a new line, after . ! ?)
/// and words in capitals ("BUDGET") say nothing either way. Lines of subtitles are
/// joined with new lines. Same rules as backend migration 00015.
Map<String, int> lemmaCounts(String text, Map<String, String> forms) {
  final groups = <String, ({String? lemma, String low, int n, bool allCaps, int midCaps, int lower})>{};
  final folded = text.replaceAll('’', "'").replaceAll('‘', "'");
  var prevEnd = 0;
  for (final m in _token.allMatches(folded)) {
    final tok = m.group(0)!;
    final initial = prevEnd == 0 || _sentenceEnd.hasMatch(folded.substring(prevEnd, m.start));
    prevEnd = m.end;
    final low = tok.toLowerCase();
    if (low.length < 3 || low.length > 40 || low.contains("'")) continue;
    final lemma = forms[low];
    final key = lemma ?? low;
    final g = groups[key];
    final caps = _capital.hasMatch(tok);
    final mid = !initial && _titleCase.hasMatch(tok) ? 1 : 0;
    final lower = caps ? 0 : 1;
    groups[key] = g == null
        ? (lemma: lemma, low: low, n: 1, allCaps: caps, midCaps: mid, lower: lower)
        : (
            lemma: g.lemma ?? lemma,
            low: low.compareTo(g.low) < 0 ? low : g.low,
            n: g.n + 1,
            allCaps: g.allCaps && caps,
            midCaps: g.midCaps + mid,
            lower: g.lower + lower,
          );
  }
  final out = <String, int>{};
  String name(String low) => '${low[0].toUpperCase()}${low.substring(1)}';
  for (final g in groups.values) {
    final lemma = g.midCaps > g.lower ? name(g.low) : g.lemma ?? (g.allCaps ? name(g.low) : g.low);
    out[lemma] = (out[lemma] ?? 0) + g.n;
  }
  return out;
}

/// How a lemma occurs in a channel's sampled videos and in the catalog.
class VocabStat {
  const VocabStat(this.lemma, {required this.videos, required this.hits, required this.df});
  final String lemma;
  final int videos, hits, df;
}

/// A ranked candidate word.
class VocabWord {
  const VocabWord(this.lemma, this.score, this.tier);
  final String lemma;
  final double score;
  final int tier;
}

final _plain = RegExp(r'^[a-z]{3,40}$');

/// Frequent in the channel (damped), spread over its videos, rare in the catalog
/// (inverse document frequency). Basic words, names and non-letter words are left out;
/// a word must occur in two videos once three or more are sampled.
List<VocabWord> rankVocab(Iterable<VocabStat> stats, {required int sampled, required int catalog}) {
  final minVideos = sampled >= 3 ? 2 : 1;
  final out = <VocabWord>[];
  for (final s in stats) {
    if (!_plain.hasMatch(s.lemma) || s.videos < minVideos || s.hits <= 0) continue;
    final tier = vocabTierOf(s.lemma);
    if (tier == 1) continue;
    final spread = s.videos / math.max(sampled, 1);
    final df = math.min(math.max(s.df, s.videos), math.max(catalog, s.videos));
    final idf = math.log((math.max(catalog, 1) + 1) / (df + 1)) + 1;
    final score = math.log(1 + s.hits) * math.sqrt(spread) * idf;
    out.add(VocabWord(s.lemma, (score * 1000).roundToDouble() / 1000, tier));
  }
  out.sort((a, b) => a.score != b.score ? b.score.compareTo(a.score) : a.lemma.compareTo(b.lemma));
  return out.length > vocabMaxCandidates ? out.sublist(0, vocabMaxCandidates) : out;
}

/// The words suited to a learner [level], best first.
List<VocabWord> vocabForLevel(List<VocabWord> words, double level) => [
  for (final w in words)
    if (!(w.tier == 2 && level >= vocabCommonFromLevel)) w,
];

/// The longest meaning a chip shows, in characters.
const chipGlossMaxRunes = 28;

/// The meaning shown beside [lemma] on a chip: its first two senses when they fit
/// ("button" -> "cúc áo; nút bấm"), else the first. A chip showing only the first
/// sense taught the wrong one: "button -> cúc áo" (a shirt button) on a phone
/// channel (QA round 5 M4). A sense that only repeats the word (a loanword such as
/// "chip" = "Chip") says nothing and is left out; '' when no sense is left.
/// Same rules as the API (internal/vocab ChipGloss).
String chipGloss(String lemma, String meaning) {
  final senses = <String>[];
  for (final part in meaning.split(';')) {
    final s = _firstSense(part);
    if (s.isEmpty || s.toLowerCase() == lemma.toLowerCase() || senses.contains(s)) continue;
    senses.add(s);
  }
  if (senses.isEmpty) return '';
  if (senses.length > 1) {
    final two = '${senses[0]}; ${senses[1]}';
    if (two.runes.length <= chipGlossMaxRunes) return two;
  }
  return _chipSized(senses.first);
}

/// First meaning of a gloss ("ngân sách; dự toán" -> "ngân sách"), chip-sized.
String shortGloss(String meaning) => _chipSized(_firstSense(meaning));

/// The first sense of a gloss, without a note in brackets ("tiền thuê (nhà)").
String _firstSense(String meaning) {
  var m = meaning.trim();
  final cut = m.indexOf(RegExp('[;,/]'));
  if (cut > 0) m = m.substring(0, cut).trim();
  final paren = m.indexOf(' (');
  if (paren > 0) m = m.substring(0, paren).trim();
  return m;
}

String _chipSized(String m) {
  final runes = m.runes.toList();
  return runes.length > chipGlossMaxRunes ? '${String.fromCharCodes(runes.take(chipGlossMaxRunes - 1)).trim()}…' : m;
}

/// How a lemma is printed on a chip or a word card. Lemmas are stored lower-case, so
/// an initialism the dictionary keeps lower-case ("gdp") is shown in capitals ("GDP"):
/// 2-5 letters with no vowel. Interjections, titles and units without vowels ("hmm",
/// "mr", "km") are kept. The pronoun "i" and its contractions ("i'm", "i'll", "i've",
/// "i'd") are written with a capital I (QA round 7 Android L7).
String displayLemma(String lemma) {
  if (lemma == 'i' || RegExp(r"^i['’](m|ll|ve|d)$").hasMatch(lemma)) return 'I${lemma.substring(1)}';
  if (!RegExp(r'^[a-z]{2,5}$').hasMatch(lemma) || RegExp('[aeiouy]').hasMatch(lemma)) return lemma;
  return _noVowelWords.contains(lemma) ? lemma : lemma.toUpperCase();
}

const _noVowelWords = {
  ...{'hmm', 'hmmm', 'mmm', 'mm', 'hm', 'shh', 'sh', 'ssh', 'psst', 'pst', 'brr', 'brrr', 'grr', 'grrr', 'tsk', 'pfft', 'zzz', 'nth', 'cwm', 'crwth'},
  ...{'mr', 'mrs', 'ms', 'dr', 'st', 'nd', 'rd', 'th', 'vs'},
  ...{'ft', 'kg', 'km', 'cm', 'ml', 'mg', 'lb', 'lbs', 'hr', 'hrs', 'pt', 'yr', 'yrs', 'mph', 'kph', 'sq'},
};
