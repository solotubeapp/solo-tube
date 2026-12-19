import { normalizeWord } from './tokenize';

/** One dictionary entry (deploy/web-preview/data/dict.vi.json, API /v1/dict). */
export interface DictEntry {
  lemma: string;
  pos: string;
  ipaUs: string;
  ipaUk: string;
  meaning: string;
  definition: string;
  tip: string;
  audio: { us: string; uk: string; usSlow: string; ukSlow: string };
}

/** A ranked word of a video ("New words for you"); tier 2 = everyday word, hidden from B1 up. */
export interface VocabWord {
  lemma: string;
  tier: number;
  n: number;
}

/** A dictionary, or the slice of one a video needs: entries by lemma, inflected forms -> lemma. */
export interface Dict {
  entries: Record<string, DictEntry>;
  forms: Record<string, string>;
  vocab: VocabWord[];
}

type Raw = Record<string, unknown>;
const s = (v: unknown) => (typeof v === 'string' ? v : '');

/** Audio paths in the export are relative ("data/audio/v1/…"); served from `audioBase`. */
export function toEntry(raw: Raw, audioBase = ''): DictEntry {
  const a = (k: string) => {
    const p = s(raw[k]);
    if (!p || /^https?:\/\//.test(p)) return p;
    return `${audioBase}/${p.replace(/^\/+/, '')}`;
  };
  return {
    lemma: s(raw.lemma),
    pos: s(raw.pos),
    ipaUs: s(raw.ipa_us),
    ipaUk: s(raw.ipa_uk),
    meaning: s(raw.meaning),
    definition: s(raw.definition),
    tip: s(raw.tip),
    audio: { us: a('audio_us'), uk: a('audio_uk'), usSlow: a('audio_us_slow'), ukSlow: a('audio_uk_slow') },
  };
}

export function toDict(raw: unknown, audioBase = ''): Dict {
  const r = (raw && typeof raw === 'object' ? raw : {}) as Raw;
  const entries: Record<string, DictEntry> = {};
  for (const [k, v] of Object.entries((r.entries as Raw | undefined) ?? {})) {
    if (v && typeof v === 'object') entries[k] = toEntry(v as Raw, audioBase);
  }
  const forms: Record<string, string> = {};
  for (const [k, v] of Object.entries((r.forms as Raw | undefined) ?? {})) if (typeof v === 'string') forms[k] = v;
  const vocab: VocabWord[] = [];
  for (const v of Array.isArray(r.vocab) ? (r.vocab as Raw[]) : []) {
    if (v && typeof v.lemma === 'string' && entries[v.lemma]) vocab.push({ lemma: v.lemma, tier: Number(v.tier) || 3, n: Number(v.n) || 1 });
  }
  return { entries, forms, vocab };
}

/** The lemma a clicked word belongs to ("resources" -> "resource"), or null if unknown. */
/**
 * How a lemma is written: the dictionary keys initialisms in lower case ("gdp"); its tip
 * spells them out ("G-D-P"), so show them in capitals.
 */
export function headword(lemma: string, e: Pick<DictEntry, 'tip'> | null | undefined): string {
  const up = lemma.toUpperCase();
  return e && lemma.length > 1 && lemma !== up && e.tip.includes(up.split('').join('-')) ? up : lemma;
}

export function lemmaOf(dict: Dict, word: string): string | null {
  const key = normalizeWord(word);
  if (!key) return null;
  const lemma = dict.forms[key] ?? key;
  if (dict.entries[lemma]) return lemma;
  return dict.entries[key] ? key : null;
}

export function lookup(dict: Dict, word: string): DictEntry | null {
  const l = lemmaOf(dict, word);
  return l ? dict.entries[l]! : null;
}

/** How the clicked form relates to its lemma, for the "noun · plural of resource" line. */
export type FormKind = 'same' | 'plural' | 'past' | 'ing' | 'third' | 'comparative' | 'superlative' | 'form';

export function formKind(word: string, entry: Pick<DictEntry, 'lemma' | 'pos'>): FormKind {
  const w = normalizeWord(word);
  const l = entry.lemma.toLowerCase();
  if (w === l) return 'same';
  const pos = entry.pos.toLowerCase();
  if (w.endsWith('ing')) return 'ing';
  if (pos.startsWith('verb')) {
    if (w.endsWith('ed') || w.endsWith('en')) return 'past';
    if (w.endsWith('s')) return 'third';
  }
  if (pos.startsWith('noun') && w.endsWith('s')) return 'plural';
  if (pos.startsWith('adj')) {
    if (w.endsWith('er')) return 'comparative';
    if (w.endsWith('est')) return 'superlative';
  }
  return 'form';
}
