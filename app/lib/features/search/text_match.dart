/// Text matching for on-device search (static preview mode). Mirrors the server:
/// lower case, accents folded, words of letters and digits, prefix matching.
library;

const _folds = {
  'a': 'àáâãäåāăąạảấầẩẫậắằẳẵặ',
  'c': 'çćĉċč',
  'd': 'ďđ',
  'e': 'èéêëēĕėęěẹẻẽếềểễệ',
  'g': 'ĝğġģ',
  'i': 'ìíîïĩīĭįıỉị',
  'n': 'ñńņňŉ',
  'o': 'òóôõöøōŏőơọỏốồổỗộớờởỡợ',
  'u': 'ùúûüũūŭůűųưụủứừửữự',
  'y': 'ýÿŷỳỵỷỹ',
  's': 'śŝşš',
  'z': 'źżž',
};

final Map<int, String> _foldMap = {
  for (final e in _folds.entries)
    for (final r in e.value.runes) r: e.key,
};

/// Lower-cases and removes accents ("Café Hà Nội" -> "cafe ha noi").
String foldText(String s) {
  final b = StringBuffer();
  for (final r in s.toLowerCase().runes) {
    b.write(_foldMap[r] ?? String.fromCharCode(r));
  }
  return b.toString();
}

final _nonWord = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

/// Words of a query or document, folded. At most [max] words.
List<String> searchWords(String s, {int max = 1 << 30}) {
  final out = <String>[];
  for (final w in foldText(s).split(_nonWord)) {
    if (w.isEmpty) continue;
    out.add(w);
    if (out.length == max) break;
  }
  return out;
}

/// A document's words, for repeated matching.
class WordSet {
  WordSet(String text) : _words = searchWords(text).toSet();
  WordSet.of(Iterable<String> words) : _words = words.toSet();
  final Set<String> _words;

  bool get isEmpty => _words.isEmpty;

  /// True when some word of the document starts with [w] ("trav" matches "travel").
  bool hasPrefix(String w) {
    if (_words.contains(w)) return true;
    for (final d in _words) {
      if (d.startsWith(w)) return true;
    }
    return false;
  }
}
