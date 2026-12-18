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

/// How often each lemma occurs in [text]: curly apostrophes folded, contractions and
/// words under 3 letters left out; a word maps to its dictionary form through [forms]
/// (lower-case form -> lemma) when known, otherwise to its lower-case form, or to a
/// capitalised form when every occurrence is capitalised (a name, left out later).
Map<String, int> lemmaCounts(String text, Map<String, String> forms) {
  final groups = <String, ({String? lemma, String low, int n, bool allCaps})>{};
  for (final m in _token.allMatches(text.replaceAll('’', "'").replaceAll('‘', "'"))) {
    final tok = m.group(0)!;
    final low = tok.toLowerCase();
    if (low.length < 3 || low.length > 40 || low.contains("'")) continue;
    final lemma = forms[low];
    final key = lemma ?? low;
    final g = groups[key];
    final caps = _capital.hasMatch(tok);
    groups[key] = g == null
        ? (lemma: lemma, low: low, n: 1, allCaps: caps)
        : (lemma: g.lemma ?? lemma, low: low.compareTo(g.low) < 0 ? low : g.low, n: g.n + 1, allCaps: g.allCaps && caps);
  }
  final out = <String, int>{};
  for (final g in groups.values) {
    final lemma = g.lemma ?? (g.allCaps ? '${g.low[0].toUpperCase()}${g.low.substring(1)}' : g.low);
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

/// First meaning of a gloss ("ngân sách; dự toán" -> "ngân sách"), chip-sized.
/// The meaning shown beside [lemma] on a chip: its [shortGloss], or '' when that only
/// repeats the word (a loanword such as "chip" = "chip" says nothing).
String chipGloss(String lemma, String meaning) {
  final g = shortGloss(meaning);
  return g.toLowerCase() == lemma.toLowerCase() ? '' : g;
}

String shortGloss(String meaning) {
  var m = meaning.trim();
  final cut = m.indexOf(RegExp('[;,/]'));
  if (cut > 0) m = m.substring(0, cut).trim();
  final paren = m.indexOf(' (');
  if (paren > 0) m = m.substring(0, paren).trim();
  final runes = m.runes.toList();
  if (runes.length > 28) m = '${String.fromCharCodes(runes.take(27)).trim()}…';
  return m;
}

/// How a lemma is printed on a chip or a word card. Lemmas are stored lower-case, so
/// an initialism the dictionary keeps lower-case ("gdp") is shown in capitals ("GDP"):
/// 2-5 letters with no vowel. Interjections, titles and units without vowels ("hmm",
/// "mr", "km") are kept.
String displayLemma(String lemma) {
  if (!RegExp(r'^[a-z]{2,5}$').hasMatch(lemma) || RegExp('[aeiouy]').hasMatch(lemma)) return lemma;
  return _noVowelWords.contains(lemma) ? lemma : lemma.toUpperCase();
}

const _noVowelWords = {
  ...{'hmm', 'hmmm', 'mmm', 'mm', 'hm', 'shh', 'sh', 'ssh', 'psst', 'pst', 'brr', 'brrr', 'grr', 'grrr', 'tsk', 'pfft', 'zzz', 'nth', 'cwm', 'crwth'},
  ...{'mr', 'mrs', 'ms', 'dr', 'st', 'nd', 'rd', 'th', 'vs'},
  ...{'ft', 'kg', 'km', 'cm', 'ml', 'mg', 'lb', 'lbs', 'hr', 'hrs', 'pt', 'yr', 'yrs', 'mph', 'kph', 'sq'},
};
