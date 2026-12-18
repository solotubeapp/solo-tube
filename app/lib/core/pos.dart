const _short = {
  'noun': 'n.',
  'verb': 'v.',
  'adjective': 'adj.',
  'adverb': 'adv.',
  'phrasal verb': 'phr. v.',
  'preposition': 'prep.',
  'conjunction': 'conj.',
  'pronoun': 'pron.',
  'interjection': 'interj.',
  'determiner': 'det.',
  'article': 'art.',
  'numeral': 'num.',
  'number': 'num.',
  'auxiliary verb': 'aux. v.',
  'modal verb': 'modal v.',
  'exclamation': 'excl.',
  'phrase': 'phr.',
  'idiom': 'idiom',
};

/// The short part-of-speech label used in word lists: "noun" → "n.", and every
/// part of a list ("noun, verb, adjective" → "n., v., adj."), so all rows read
/// the same. Unknown parts are kept as they are.
String shortPos(String pos) {
  final parts = pos.split(RegExp(r'\s*[,/;]\s*')).map((p) => p.trim().toLowerCase()).where((p) => p.isNotEmpty);
  return parts.map((p) => _short[p] ?? p).join(', ');
}
