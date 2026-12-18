"""Dictionary IPA -> Kokoro phonemes, and a rough distance between two transcriptions.

Kokoro v1.0 (kokoro-onnx) is driven with espeak-ng style phonemes: stress marks sit right
before the stressed vowel, long vowels carry "ː", the US flap is "ɾ", the en-gb TRAP vowel is
"a" and en-gb NEAR is "iə". The dictionary IPA is written the way learners' dictionaries
write it (stress before the syllable, "/r/", "(r)", syllable dots). `to_kokoro` rewrites the
latter into the former so the audio follows the IPA shown on the card.

`skeleton` + `distance` compare a dictionary transcription with espeak's reading of the
spelling. A large distance means one of them is wrong (often the dictionary row was written
for an inflected form, e.g. "think" -> /ˈθɪŋkɪŋ/), so the plan step sends it for review
instead of trusting either side blindly.
"""

from __future__ import annotations

import re
import unicodedata

VOWELS = set("aeiouæɑɒɔəɚɛɜɝɪʊʌɐᵻ")
STRESS = "ˈˌ"


class ConversionError(ValueError):
    pass


def _clean(ipa: str, accent: str) -> str:
    s = unicodedata.normalize("NFC", ipa.strip())
    s = s.strip("/[]").replace("/", " ").strip()
    if accent == "uk":
        s = s.replace("(r)", "")
    else:
        s = s.replace("(r)", "r")
    s = s.replace("(", "").replace(")", "")
    s = s.replace(".", "").replace("‿", " ").replace("-", " ")
    s = s.replace("'", "ˈ").replace("ˑ", "").replace(":", "ː")
    s = s.replace("g", "ɡ").replace("ʧ", "tʃ").replace("ʤ", "dʒ")
    s = s.replace("t̬", "ɾ").replace("\u032c", "").replace("\u0329", "").replace("\u0306", "")
    s = re.sub(r"\s+", " ", s)
    return s.strip()


def _move_stress(s: str) -> str:
    """Move each stress mark from the syllable onset to just before its vowel."""
    out: list[str] = []
    pending = ""
    for ch in s:
        if ch in STRESS:
            pending = ch
            continue
        if pending and (ch in VOWELS or ch == " "):
            if ch != " ":
                out.append(pending)
            pending = ""
        out.append(ch)
    if pending:
        raise ConversionError("stress mark without a vowel")
    return "".join(out)


_OBSTRUENT = "ptkbdɡfvθðszʃʒ"


def _syllabic(s: str) -> str:
    """Spell syllabic /n/ and /l/ after an obstruent with a schwa (/ˈbʌtn/ -> /ˈbʌtən/), as espeak does."""
    return re.sub(r"(?<=[" + _OBSTRUENT + r"])([nl])(?![aeiouæɑɒɔəɚɛɜɪʊʌ])", r"ə\1", s)


def _ensure_stress(word: str) -> str:
    """Give a word without any stress mark a primary stress on its first vowel (citation form)."""
    if not word or any(c in STRESS for c in word):
        return word
    for i, ch in enumerate(word):
        if ch in VOWELS:
            return word[:i] + "ˈ" + word[i:]
    return word


def to_kokoro(ipa: str, accent: str, vocab: dict | None = None) -> str:
    """Convert one dictionary IPA string to Kokoro/espeak phonemes for accent "us" or "uk"."""
    s = _clean(ipa, accent)
    if not s:
        raise ConversionError("empty IPA")
    # Rhotics.
    s = s.replace("ɝː", "ɜː").replace("ɝ", "ɜː")
    if accent == "us":
        s = re.sub(r"(ɜːr|ɜr)(?=[aeiouæɑɒɔəɛɪʊʌ])", "ɜːɹ", s)
        s = re.sub(r"ɜːr|ɜr", "ɜː", s)
        s = re.sub(r"ər(?![aeiouæɑɒɔəɚɛɜɪʊʌ])", "ɚ", s)
        s = s.replace("ɑr", "ɑːɹ").replace("ɔr", "ɔːɹ")
        s = re.sub(r"ɑ(?!ː|ɪ|ʊ)", "ɑː", s)
        s = re.sub(r"ɔ(?!ː|ɪ)", "ɔː", s)
    else:
        s = s.replace("ɚ", "ə")
        # Non-rhotic: drop /r/ that is not followed by a vowel.
        s = re.sub(r"r(?![aeiouæɑɒɔəɛɜɪʊʌ ˈˌ]|ˈ|ˌ)", "", s)
        s = s.replace("æ", "a").replace("ɪə", "iə").replace("ɛə", "eə")
    s = s.replace("r", "ɹ")
    # DRESS vowel: dictionaries write /e/, espeak writes /ɛ/ (but keep the diphthongs eɪ, eə).
    s = re.sub(r"e(?![ɪəː])", "ɛ", s)
    s = re.sub(r"ɜ(?!ː)", "ɜː", s)
    s = re.sub(r"u(?!ː)", "uː", s)
    s = s.replace("uːː", "uː")
    s = _syllabic(s)
    s = _move_stress(s)
    s = " ".join(_ensure_stress(w) for w in s.split(" "))
    if accent == "us":
        # Stressed FLEECE written /i/ (American style): /brif/ -> bɹˈiːf (unstressed /i/ stays: /ˈɛniwʌn/).
        s = re.sub(r"(?<=[ˈˌ])i(?![ːəaeiouæɑɒɔɚɛɜɪʊʌ])", "iː", s)
        # Flap /t/ between a vowel (or r) and an unstressed vowel: water -> wˈɔːɾɚ, as espeak and US speakers do.
        s = re.sub(r"(?<=[aeiouæɑɒɔəɚɛɜɪʊʌːɹ])t(?=[əɚiɪᵻ])", "ɾ", s)
    if vocab is not None:
        bad = sorted({c for c in s if c not in vocab})
        if bad:
            raise ConversionError("symbols outside the Kokoro vocabulary: " + "".join(bad))
    return s


_SKELETON_MAP = [
    ("tʃ", "C"), ("dʒ", "J"), ("ɾ", "t"), ("ɹ", "r"), ("ɚ", "ər"), ("ɝ", "ər"), ("ɜː", "ər"), ("ɜ", "ər"),
    ("ᵻ", "ɪ"), ("ɐ", "ə"), ("æ", "a"), ("ɛ", "e"), ("eɪ", "A"), ("aɪ", "I"), ("ɔɪ", "Y"), ("aʊ", "W"),
    ("oʊ", "O"), ("əʊ", "O"), ("iə", "E"), ("ɪə", "E"), ("eə", "R"), ("ʊə", "U"),
    ("ɑ", "o"), ("ɒ", "o"), ("ɔ", "o"), ("ʌ", "ə"), ("uː", "u"), ("iː", "i"), ("ʊ", "u"), ("ɪ", "i"),
]


def skeleton(ph: str) -> str:
    """A coarse phoneme string for comparing transcriptions (no stress, length or r-colouring detail)."""
    s = unicodedata.normalize("NFC", ph)
    s = s.strip("/[]")
    s = re.sub(r"[ˈˌː\.\s\-()'/]", lambda m: "" if m.group(0) != "ː" else "ː", s)
    s = s.replace("g", "ɡ").replace("t̬", "t").replace("\u032c", "")
    for a, b in _SKELETON_MAP:
        s = s.replace(a, b)
    s = s.replace("ː", "")
    # Treat post-vocalic r as optional so US and UK readings compare equal.
    s = re.sub(r"r(?![aeiouəAIYWOERU])", "", s)
    return s


def levenshtein(a: str, b: str) -> int:
    prev = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        cur = [i]
        for j, cb in enumerate(b, 1):
            cur.append(min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (ca != cb)))
        prev = cur
    return prev[-1]


def distance(a: str, b: str) -> float:
    """Normalised edit distance between two transcriptions' skeletons (0 = same, 1 = unrelated)."""
    sa, sb = skeleton(a), skeleton(b)
    if not sa and not sb:
        return 0.0
    return levenshtein(sa, sb) / max(len(sa), len(sb))


def stress_vowel_index(ph: str) -> int | None:
    """Index (in vowels) of the primary-stressed vowel of a Kokoro phoneme string, if any."""
    n = 0
    stressed = False
    prev_vowel = False
    for ch in ph:
        if ch == "ˈ":
            stressed = True
            continue
        if ch in VOWELS:
            if not prev_vowel:
                if stressed:
                    return n
                n += 1
            prev_vowel = True
        else:
            prev_vowel = False if ch not in "ː" else prev_vowel
    return None
