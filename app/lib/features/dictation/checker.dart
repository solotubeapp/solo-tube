/// Dictation answer checking: tolerant word-by-word comparison of what the learner
/// typed with the sentence they heard.
///
/// Both texts are normalised into comparable units first: case, punctuation and
/// curly quotes are ignored; contractions and their long forms match ("don't" =
/// "do not" = "dont"); numbers match in digits or words ("25" = "twenty-five");
/// hyphenated words match with spaces; a few spelling variants match ("colour" =
/// "color", "ok" = "okay"); fillers like "um" in the transcript are optional. Then
/// the units are aligned (edit distance over words), and a long word (5+ letters)
/// one typo away from the right one counts as right.
library;

/// How one word of the result is shown.
enum WordMark {
  /// Typed right.
  correct,

  /// Typed with a small typo; counts as right. [DictationToken.text] is the right spelling.
  typo,

  /// Typed wrong: [DictationToken.typed] was typed instead of [DictationToken.text].
  wrong,

  /// Not typed.
  missing,

  /// Typed but not in the sentence ([DictationToken.typed]).
  extra,
}

/// One word (or a contraction / number group) of the checked answer, in sentence order.
class DictationToken {
  const DictationToken(this.mark, {this.text = '', this.typed = ''});
  final WordMark mark;

  /// The sentence's word(s), with their punctuation ('' for [WordMark.extra]).
  final String text;

  /// What the learner typed for it ('' for correct and missing words).
  final String typed;

  bool get isRight => mark == WordMark.correct || mark == WordMark.typo;

  @override
  String toString() => '${mark.name}(${[if (text.isNotEmpty) text, if (typed.isNotEmpty) '<$typed>'].join(' ')})';
}

/// The checked answer.
class DictationResult {
  const DictationResult(this.tokens, {required this.right, required this.total});
  final List<DictationToken> tokens;

  /// Sentence words the learner got right, out of [total].
  final int right, total;

  double get score => total == 0 ? 1 : right / total;
  bool get perfect => right == total && tokens.every((t) => t.mark != WordMark.extra);

  /// The sentence words the learner missed or got wrong, in order, without punctuation.
  List<String> get missedWords => [
    for (final t in tokens)
      if (t.mark == WordMark.wrong || t.mark == WordMark.missing) _bare(t.text),
  ];
}

/// Compares [typed] with [expected].
DictationResult checkDictation(String expected, String typed) {
  final exp = _units(expected);
  final got = _units(typed);
  final ops = _align(exp.units, got.units);
  final tokens = <DictationToken>[];
  var right = 0, total = 0;
  // Units of one written word (a contraction, a number group) are judged together.
  var k = 0;
  while (k < ops.length) {
    final op = ops[k];
    if (op.e == null) {
      tokens.add(DictationToken(WordMark.extra, typed: got.textOfUnits([op.g!])));
      k++;
      continue;
    }
    final from = exp.units[op.e!].from;
    final group = <_Step>[];
    while (k < ops.length && (ops[k].e == null ? _insideGroup(ops, k, exp, from) : exp.units[ops[k].e!].from == from)) {
      group.add(ops[k]);
      k++;
    }
    final eUnits = [
      for (final g in group)
        if (g.e != null) exp.units[g.e!],
    ];
    final gIdx = [
      for (final g in group)
        if (g.g != null) g.g!,
    ];
    final text = exp.textOf(eUnits);
    if (eUnits.every((u) => u.optional)) {
      // A filler ("um"): never required; typed or not, it is not counted.
      if (group.any((g) => g.kind == _Op.match || g.kind == _Op.typo)) tokens.add(DictationToken(WordMark.correct, text: text));
      continue;
    }
    total++;
    final kinds = {
      for (final g in group)
        if (!(g.e != null && exp.units[g.e!].optional && g.kind == _Op.del)) g.kind,
    };
    if (kinds.every((x) => x == _Op.match)) {
      right++;
      tokens.add(DictationToken(WordMark.correct, text: text));
    } else if (kinds.every((x) => x == _Op.match || x == _Op.typo)) {
      right++;
      tokens.add(DictationToken(WordMark.typo, text: text, typed: got.textOfUnits(gIdx)));
    } else if (gIdx.isEmpty) {
      tokens.add(DictationToken(WordMark.missing, text: text));
    } else {
      tokens.add(DictationToken(WordMark.wrong, text: text, typed: got.textOfUnits(gIdx)));
    }
  }
  return DictationResult(tokens, right: right, total: total);
}

/// Whether the insertion at ops[k] sits between two units of the same written word
/// (then it belongs to that word, e.g. typed "do n't" for "don't").
bool _insideGroup(List<_Step> ops, int k, _Units exp, int from) {
  for (var j = k + 1; j < ops.length; j++) {
    if (ops[j].e != null) return exp.units[ops[j].e!].from == from;
  }
  return false;
}

/// The first letter of every word and a dot for the rest ("T.... h... l...."), as a hint.
String dictationHint(String sentence) => sentence
    .split(RegExp(r'\s+'))
    .where((w) => w.isNotEmpty)
    .map((w) {
      var seenLetter = false;
      return w.split('').map((c) {
        if (!RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(c)) return c;
        if (!seenLetter) {
          seenLetter = true;
          return c;
        }
        return '_';
      }).join();
    })
    .join(' ');

/// Number of words in [s] (for picking sentences of a good length).
int wordCount(String s) => RegExp(r"[\p{L}\p{N}]+(?:['’][\p{L}]+)?", unicode: true).allMatches(s).length;

String _bare(String s) => s.replaceAll(RegExp(r"^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$", unicode: true), '');

// ------------------------------------------------------------------ normalising

class _Unit {
  _Unit(this.norm, this.from, this.to, {this.optional = false});
  String norm;

  /// Range of source words (inclusive) this unit comes from.
  final int from, to;
  final bool optional;
}

class _Units {
  _Units(this.words, this.units);

  /// Source words with their punctuation, as written.
  final List<String> words;
  final List<_Unit> units;

  /// The source words covered by [us], as written.
  String textOf(List<_Unit> us) {
    if (us.isEmpty) return '';
    var lo = us.first.from, hi = us.first.to;
    for (final u in us) {
      if (u.from < lo) lo = u.from;
      if (u.to > hi) hi = u.to;
    }
    return words.sublist(lo, hi + 1).join(' ');
  }

  String textOfUnits(List<int> idx) => textOf([for (final i in idx) units[i]]);
}

const _fillers = {'um', 'uh', 'erm', 'er', 'hmm', 'mm', 'ah', 'uhm', 'umm'};

/// Words after which "is/has" can be written "'s" and "would/had" "'d".
const _pronouns = {'i', 'you', 'he', 'she', 'it', 'we', 'they', 'that', 'there', 'here', 'who', 'what', 'where', 'when', 'why', 'how', 'this'};

/// Contractions often typed without the apostrophe, and spoken forms.
const _bareContractions = {
  'dont': ['do', 'not'],
  'doesnt': ['does', 'not'],
  'didnt': ['did', 'not'],
  'isnt': ['is', 'not'],
  'arent': ['are', 'not'],
  'wasnt': ['was', 'not'],
  'werent': ['were', 'not'],
  'havent': ['have', 'not'],
  'hasnt': ['has', 'not'],
  'hadnt': ['had', 'not'],
  'couldnt': ['could', 'not'],
  'shouldnt': ['should', 'not'],
  'wouldnt': ['would', 'not'],
  'mustnt': ['must', 'not'],
  'cant': ['can', 'not'],
  'cannot': ['can', 'not'],
  'wont': ['will', 'not'],
  'im': ['i', 'am'],
  'ive': ['i', 'have'],
  'youre': ['you', 'are'],
  'youve': ['you', 'have'],
  'youll': ['you', 'will'],
  'theyre': ['they', 'are'],
  'theyve': ['they', 'have'],
  'weve': ['we', 'have'],
  'thats': ['that', 'is'],
  'whats': ['what', 'is'],
  'theres': ['there', 'is'],
  'gonna': ['going', 'to'],
  'wanna': ['want', 'to'],
  'gotta': ['got', 'to'],
  'alright': ['all', 'right'],
};

/// Spelling variants -> one form.
const _variants = {
  'colour': 'color',
  'colours': 'colors',
  'favourite': 'favorite',
  'favourites': 'favorites',
  'favour': 'favor',
  'honour': 'honor',
  'labour': 'labor',
  'neighbour': 'neighbor',
  'neighbours': 'neighbors',
  'behaviour': 'behavior',
  'centre': 'center',
  'centres': 'centers',
  'metre': 'meter',
  'metres': 'meters',
  'theatre': 'theater',
  'litre': 'liter',
  'realise': 'realize',
  'realised': 'realized',
  'organise': 'organize',
  'organised': 'organized',
  'recognise': 'recognize',
  'apologise': 'apologize',
  'travelled': 'traveled',
  'travelling': 'traveling',
  'cancelled': 'canceled',
  'grey': 'gray',
  'okay': 'ok',
  'percent': '%',
  'mr': 'mister',
  'mrs': 'missus',
  'dr': 'doctor',
  'vs': 'versus',
  '&': 'and',
  'til': 'until',
  'till': 'until',
  'cause': 'because',
  'cuz': 'because',
};

const _ones = {
  'zero': 0,
  'one': 1,
  'two': 2,
  'three': 3,
  'four': 4,
  'five': 5,
  'six': 6,
  'seven': 7,
  'eight': 8,
  'nine': 9,
  'ten': 10,
  'eleven': 11,
  'twelve': 12,
  'thirteen': 13,
  'fourteen': 14,
  'fifteen': 15,
  'sixteen': 16,
  'seventeen': 17,
  'eighteen': 18,
  'nineteen': 19,
};
const _tens = {'twenty': 20, 'thirty': 30, 'forty': 40, 'fifty': 50, 'sixty': 60, 'seventy': 70, 'eighty': 80, 'ninety': 90};
const _scales = {'hundred': 100, 'thousand': 1000, 'million': 1000000, 'billion': 1000000000};
const _ordinals = {
  'first': 1,
  'second': 2,
  'third': 3,
  'fourth': 4,
  'fifth': 5,
  'sixth': 6,
  'seventh': 7,
  'eighth': 8,
  'ninth': 9,
  'tenth': 10,
  'eleventh': 11,
  'twelfth': 12,
  'thirteenth': 13,
  'fourteenth': 14,
  'fifteenth': 15,
  'sixteenth': 16,
  'seventeenth': 17,
  'eighteenth': 18,
  'nineteenth': 19,
  'twentieth': 20,
  'thirtieth': 30,
};

/// A cleaned word: lower case, straight apostrophes, no surrounding punctuation.
String _clean(String w) {
  var s = w.toLowerCase().replaceAll(RegExp('[’‘`´]'), "'");
  s = s.replaceAll(RegExp(r"^[^\p{L}\p{N}$%&']+|[^\p{L}\p{N}%&']+$", unicode: true), '');
  s = s.replaceAll(RegExp(r"^'+"), '');
  if (s.endsWith("s'")) {
    s = s.substring(0, s.length - 1); // plural possessive: "parents'" = "parents"
  } else {
    s = s.replaceAll(RegExp(r"'+$"), '');
  }
  return s;
}

_Units _units(String text) {
  final words = text.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  // 1. Each source word -> raw pieces (hyphens, $5, 50%, 1,000, 21st), with its index.
  final pieces = <(String, int)>[];
  for (var i = 0; i < words.length; i++) {
    final c = _clean(words[i]);
    if (c.isEmpty) continue;
    for (var part in c.split(RegExp(r'[-–—/]+'))) {
      if (part.isEmpty) continue;
      if (RegExp(r'^\$\d').hasMatch(part)) {
        pieces.add((part.substring(1).replaceAll(',', ''), i));
        pieces.add(('dollars', i));
        continue;
      }
      if (RegExp(r'^\d[\d,.]*%$').hasMatch(part)) {
        pieces.add((part.substring(0, part.length - 1).replaceAll(',', ''), i));
        pieces.add(('%', i));
        continue;
      }
      if (RegExp(r'^\d{1,3}(,\d{3})+(\.\d+)?$').hasMatch(part)) part = part.replaceAll(',', '');
      final ord = RegExp(r'^(\d+)(st|nd|rd|th)$').firstMatch(part);
      if (ord != null) {
        pieces.add(('#${ord.group(1)}', i));
        continue;
      }
      pieces.add((part, i));
    }
  }
  // 2. Numbers, ordinals, contractions, variants -> comparable units.
  final units = <_Unit>[];
  var k = 0;
  while (k < pieces.length) {
    final (p, i) = pieces[k];
    final num = _readNumber(pieces, k);
    if (num != null) {
      var (value, end) = num;
      // "twenty first" = 21st.
      final ord = end < pieces.length ? _ordinals[pieces[end].$1] : null;
      if (ord != null && ord < 10 && value >= 20 && value % 10 == 0) {
        units.add(_Unit('#${value + ord}', i, pieces[end].$2));
        k = end + 1;
        continue;
      }
      units.add(_Unit('$value', i, pieces[end - 1].$2));
      k = end;
      continue;
    }
    if (_ordinals.containsKey(p)) {
      units.add(_Unit('#${_ordinals[p]}', i, i));
    } else {
      for (final w in _expand(p)) {
        units.add(_Unit(w, i, i, optional: _fillers.contains(w)));
      }
    }
    k++;
  }
  // 3. After a pronoun, "is"/"has" = "'s" and "would"/"had" = "'d" (it's = it is = it has).
  for (var j = 1; j < units.length; j++) {
    if (!_pronouns.contains(units[j - 1].norm)) continue;
    switch (units[j].norm) {
      case 'is' || 'has' || "'s":
        units[j].norm = "'s";
      case 'would' || 'had' || "'d":
        units[j].norm = "'d";
    }
  }
  return _Units(words, units);
}

/// One written word -> its comparable unit(s): contractions are expanded ("don't" ->
/// do not), possessives lose the apostrophe ("John's" -> johns).
List<String> _expand(String w) {
  final bare = _bareContractions[w];
  if (bare != null) return bare;
  final v = _variants[w];
  if (v != null) return [v];
  final m = RegExp(r"^([a-z]+)'([a-z]+)$").firstMatch(w);
  if (m == null) return [w.replaceAll("'", '')];
  final a = m.group(1)!, b = m.group(2)!;
  switch (b) {
    case 't' when a.endsWith('n'):
      final base = a.substring(0, a.length - 1);
      return [
        switch (base) {
          'ca' => 'can',
          'wo' => 'will',
          'sha' => 'shall',
          'ai' => 'am',
          _ => base,
        },
        'not',
      ];
    case 'm':
      return [a, 'am'];
    case 're':
      return [a, 'are'];
    case 've':
      return [a, 'have'];
    case 'll':
      return [a, 'will'];
    case 'd':
      return [a, "'d"];
    case 's':
      if (a == 'let') return ['let', 'us'];
      if (_pronouns.contains(a)) return [a, "'s"];
      return ['${a}s']; // possessive or "John's here": "Johns"
  }
  return ['$a$b'];
}

/// Reads a number at pieces[k] ("25", "twenty five", "one hundred and five", "a
/// thousand"): returns (value, end index exclusive), or null.
(int, int)? _readNumber(List<(String, int)> pieces, int k) {
  final first = pieces[k].$1;
  if (RegExp(r'^\d+$').hasMatch(first)) return (int.parse(first), k + 1);
  var total = 0, current = 0, j = k;
  var any = false;
  while (j < pieces.length) {
    final w = pieces[j].$1;
    final next = j + 1 < pieces.length ? pieces[j + 1].$1 : '';
    if (_ones.containsKey(w)) {
      current += _ones[w]!;
    } else if (_tens.containsKey(w)) {
      current += _tens[w]!;
    } else if (_scales.containsKey(w) && (any || j > k)) {
      final s = _scales[w]!;
      if (current == 0) current = 1;
      if (s == 100) {
        current *= 100;
      } else {
        total += current * s;
        current = 0;
      }
    } else if (w == 'and' && any && (_ones.containsKey(next) || _tens.containsKey(next))) {
      j++; // "one hundred and five"
      continue;
    } else if (w == 'a' && !any && j == k && _scales.containsKey(next)) {
      j++; // "a hundred"
      continue;
    } else {
      break;
    }
    any = true;
    j++;
  }
  if (!any) return null;
  return (total + current, j);
}

// ------------------------------------------------------------------ aligning

enum _Op { match, typo, sub, del, ins }

class _Step {
  const _Step(this.kind, this.e, this.g);
  final _Op kind;
  final int? e, g;
}

bool _isTypo(String expected, String typed) {
  if (expected.length < 5 || expected.contains('+') || RegExp(r'^#?\d').hasMatch(expected) || RegExp(r'\d').hasMatch(typed)) return false;
  return _damerau1(expected, typed);
}

/// Whether a and b are at most one edit apart (insert, delete, substitute, swap neighbours).
bool _damerau1(String a, String b) {
  if (a == b) return true;
  final la = a.length, lb = b.length;
  if ((la - lb).abs() > 1) return false;
  var i = 0;
  while (i < la && i < lb && a[i] == b[i]) {
    i++;
  }
  if (la == lb) {
    if (a.substring(i + 1) == b.substring(i + 1)) return true; // substitution
    return i + 1 < la && a[i] == b[i + 1] && a[i + 1] == b[i] && a.substring(i + 2) == b.substring(i + 2); // swap
  }
  return la > lb ? a.substring(i + 1) == b.substring(i) : a.substring(i) == b.substring(i + 1);
}

/// Edit-distance alignment of units. Optional (filler) units cost nothing to skip.
List<_Step> _align(List<_Unit> exp, List<_Unit> got) {
  final n = exp.length, m = got.length;
  const inf = 1 << 30;
  // Costs in quarters so a typo (1) is preferred over a substitution (4).
  final cost = List.generate(n + 1, (_) => List.filled(m + 1, inf));
  cost[0][0] = 0;
  for (var i = 0; i <= n; i++) {
    for (var j = 0; j <= m; j++) {
      final c = cost[i][j];
      if (c == inf) continue;
      if (i < n) {
        final d = c + (exp[i].optional ? 0 : 4);
        if (d < cost[i + 1][j]) cost[i + 1][j] = d;
      }
      if (j < m) {
        final d = c + 4;
        if (d < cost[i][j + 1]) cost[i][j + 1] = d;
      }
      if (i < n && j < m) {
        final e = exp[i].norm, g = got[j].norm;
        final d = c + (e == g ? 0 : (_isTypo(e, g) ? 1 : 5));
        if (d < cost[i + 1][j + 1]) cost[i + 1][j + 1] = d;
      }
    }
  }
  // Backtrack.
  final steps = <_Step>[];
  var i = n, j = m;
  while (i > 0 || j > 0) {
    final c = cost[i][j];
    if (i > 0 && j > 0) {
      final e = exp[i - 1].norm, g = got[j - 1].norm;
      final w = e == g ? 0 : (_isTypo(e, g) ? 1 : 5);
      if (cost[i - 1][j - 1] + w == c) {
        steps.add(_Step(w == 0 ? _Op.match : (w == 1 ? _Op.typo : _Op.sub), i - 1, j - 1));
        i--;
        j--;
        continue;
      }
    }
    if (i > 0 && cost[i - 1][j] + (exp[i - 1].optional ? 0 : 4) == c) {
      steps.add(_Step(_Op.del, i - 1, null));
      i--;
      continue;
    }
    steps.add(_Step(_Op.ins, null, j - 1));
    j--;
  }
  return steps.reversed.toList();
}
