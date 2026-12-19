// Builds the per-video data the web app loads in the browser, from the preview export
// (deploy/web-preview/data, or STATIC_DATA_DIR): public/data/dict/<id>.json holds only
// the dictionary entries and forms a video's subtitles use (the full dictionary is ~1 MB),
// public/data/explain/<id>.json the AI explanations, public/data/audio/... the
// pronunciation files those entries point to, and public/data/search.json the subtitle
// lines Search looks through (the API build searches on the server instead), and
// public/data/subs/<id>.json the subtitles Clips plays (a clip's lines are cut from them),
// and public/data/dict-all.json the whole dictionary for the Words page (saved words of
// any video, and words added by hand).
// Run by `npm run build` (prebuild).
import { copyFile, mkdir, readdir, readFile, rm, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const WORD = /[\p{L}\p{N}]+(?:['’-][\p{L}\p{N}]+)*/u;

/** Same key as src/lib/words/tokenize.ts normalizeWord. */
export function normalizeWord(s) {
  let w = s.trim().toLowerCase().replace(/’/g, "'");
  w = w.replace(/^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$/gu, '');
  if (w.endsWith("'s")) w = w.slice(0, -2);
  return w;
}

/** Dictionary keys of every word in the cues. */
export function wordsOf(cues) {
  const out = new Set();
  for (const c of cues) {
    for (const part of String(c.en ?? '').split(' ')) {
      const m = WORD.exec(part);
      if (m) out.add(normalizeWord(m[0]));
    }
  }
  return out;
}

/** The entries and forms `words` need. */
export function dictSubset(dict, words) {
  const entries = {};
  const forms = {};
  for (const w of words) {
    const lemma = dict.forms?.[w] ?? w;
    const e = dict.entries?.[lemma] ?? dict.entries?.[w];
    if (!e) continue;
    const key = dict.entries[lemma] ? lemma : w;
    entries[key] = e;
    if (key !== w) forms[w] = key;
  }
  return { entries, forms };
}

/** Tiers from backend/internal/vocab/basic_en.txt: 1 basic (never shown), 2 everyday (shown below B1). */
export function parseTiers(text) {
  const out = new Map();
  let tier = 0;
  for (const raw of text.split('\n')) {
    const line = raw.trim();
    if (!line || line.startsWith('#')) continue;
    if (line === '[tier1]') tier = 1;
    else if (line === '[tier2]') tier = 2;
    else if (tier && !out.has(line)) out.set(line, tier);
  }
  return out;
}

/** How often each dictionary lemma occurs in the cues (lemma -> hits). */
export function lemmaHits(cues, sub) {
  const hits = new Map();
  for (const c of cues) {
    for (const part of String(c.en ?? '').split(' ')) {
      const m = WORD.exec(part);
      if (!m) continue;
      const w = normalizeWord(m[0]);
      const lemma = sub.forms[w] ?? w;
      if (sub.entries[lemma]) hits.set(lemma, (hits.get(lemma) ?? 0) + 1);
    }
  }
  return hits;
}

/**
 * "New words for you" on the Watch page: the video's words ranked like the API ranks a
 * channel's (internal/vocab Rank): frequent here (damped), rare in the catalog (idf).
 * Basic words and anything but plain lower-case words are left out; tier 2 words are
 * kept with their tier so the page can hide them from B1 up.
 */
export function rankVocab(hits, df, catalogSize, tiers, max = 30) {
  const out = [];
  for (const [lemma, n] of hits) {
    if (!/^[a-z]{3,40}$/.test(lemma)) continue;
    const tier = tiers.get(lemma) ?? 3;
    if (tier === 1) continue;
    const idf = Math.log((catalogSize + 1) / ((df.get(lemma) ?? 1) + 1)) + 1;
    out.push({ lemma, tier, n, score: Math.round(Math.log1p(n) * idf * 1000) / 1000 });
  }
  out.sort((a, b) => b.score - a.score || (a.lemma < b.lemma ? -1 : 1));
  return out.slice(0, max).map(({ lemma, tier, n }) => ({ lemma, tier, n }));
}

const AUDIO_KEYS = ['audio_us', 'audio_uk', 'audio_us_slow', 'audio_uk_slow'];

/** Relative audio paths ("data/audio/v1/…") the entries point to. */
export function audioOf(entries) {
  const out = new Set();
  for (const e of Object.values(entries)) {
    for (const k of AUDIO_KEYS) {
      const p = e[k];
      if (typeof p === 'string' && p.startsWith('data/audio/')) out.add(p);
    }
  }
  return out;
}

/**
 * Search's static index: every subtitle line as [i, start, en, vi], and the word forms
 * the subtitles use ("resources" -> "resource"), so a search finds every form.
 */
export function searchIndex(perVideo) {
  const forms = {};
  for (const { sub } of perVideo) Object.assign(forms, sub.forms);
  return {
    videos: perVideo.map(({ id, cues }) => ({
      id,
      cues: cues.filter((c) => typeof c.en === 'string').map((c) => [c.i, c.s, c.en, typeof c.tr === 'string' ? c.tr : '']),
    })),
    forms,
  };
}

/** A video's subtitles for the browser: only the fields the player uses. */
export function subsFile(cues) {
  return { cues: cues.map(({ i, s, e, en, tr }) => ({ i, s, e, en, tr })) };
}

export async function prepare({ src, out, tiersFile, log = () => {} }) {
  const read = async (p) => JSON.parse(await readFile(path.join(src, p), 'utf8'));
  const catalog = await read('catalog.json');
  const dict = await read('dict.vi.json');
  const tiers = parseTiers(await readFile(tiersFile, 'utf8'));
  await rm(out, { recursive: true, force: true });
  await mkdir(path.join(out, 'dict'), { recursive: true });
  await mkdir(path.join(out, 'explain'), { recursive: true });
  await mkdir(path.join(out, 'subs'), { recursive: true });
  const audio = new Set();
  const perVideo = [];
  for (const v of catalog.videos ?? []) {
    if (!/^[A-Za-z0-9_-]{11}$/.test(String(v.id))) continue;
    let cues = [];
    try {
      cues = (await read(`subs/${v.id}.vi.json`)).cues ?? [];
    } catch {
      // No subtitles: the Watch page shows "no subtitles yet".
    }
    const sub = dictSubset(dict, wordsOf(cues));
    perVideo.push({ id: v.id, sub, cues, hits: lemmaHits(cues, sub) });
  }
  const df = new Map();
  for (const { hits } of perVideo) for (const lemma of hits.keys()) df.set(lemma, (df.get(lemma) ?? 0) + 1);
  for (const { id, sub, hits, cues } of perVideo) {
    await writeFile(path.join(out, 'subs', `${id}.json`), JSON.stringify(subsFile(cues)));
    for (const a of audioOf(sub.entries)) audio.add(a);
    const vocab = rankVocab(hits, df, perVideo.length, tiers);
    await writeFile(path.join(out, 'dict', `${id}.json`), JSON.stringify({ ...sub, vocab }));
    try {
      await copyFile(path.join(src, 'explain', `${id}.vi.json`), path.join(out, 'explain', `${id}.json`));
    } catch {
      // Not generated for this video yet: AI explain says so.
    }
  }
  await writeFile(path.join(out, 'search.json'), JSON.stringify(searchIndex(perVideo)));
  const all = { entries: dict.entries ?? {}, forms: dict.forms ?? {} };
  await writeFile(path.join(out, 'dict-all.json'), JSON.stringify(all));
  for (const a of audioOf(all.entries)) audio.add(a);
  const videos = perVideo.length;
  for (const a of audio) {
    const to = path.join(out, a.slice('data/'.length));
    await mkdir(path.dirname(to), { recursive: true });
    await copyFile(path.join(src, a.slice('data/'.length)), to).catch(() => log(`missing audio ${a}`));
  }
  const files = await readdir(path.join(out, 'dict'));
  log(`prepared ${videos} videos, ${files.length} dictionaries, ${audio.size} audio files`);
  return { videos, audio: audio.size };
}

/* v8 ignore start -- CLI entry */
if (process.argv[1] && fileURLToPath(import.meta.url) === path.resolve(process.argv[1])) {
  const root = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
  const src = process.env.STATIC_DATA_DIR ? path.resolve(process.env.STATIC_DATA_DIR) : path.resolve(root, '../deploy/web-preview/data');
  await prepare({ src, out: path.join(root, 'public/data'), tiersFile: path.resolve(root, '../backend/internal/vocab/basic_en.txt'), log: console.log });
}
/* v8 ignore stop */
