// Builds the per-video data the web app loads in the browser, from the preview export
// (deploy/web-preview/data, or STATIC_DATA_DIR): public/data/dict/<id>.json holds only
// the dictionary entries and forms a video's subtitles use (the full dictionary is ~1 MB),
// public/data/explain/<id>.json the AI explanations, and public/data/audio/... the
// pronunciation files those entries point to. Run by `npm run build` (prebuild).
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

export async function prepare({ src, out, log = () => {} }) {
  const read = async (p) => JSON.parse(await readFile(path.join(src, p), 'utf8'));
  const catalog = await read('catalog.json');
  const dict = await read('dict.vi.json');
  await rm(out, { recursive: true, force: true });
  await mkdir(path.join(out, 'dict'), { recursive: true });
  await mkdir(path.join(out, 'explain'), { recursive: true });
  const audio = new Set();
  let videos = 0;
  for (const v of catalog.videos ?? []) {
    if (!/^[A-Za-z0-9_-]{11}$/.test(String(v.id))) continue;
    let cues = [];
    try {
      cues = (await read(`subs/${v.id}.vi.json`)).cues ?? [];
    } catch {
      // No subtitles: the Watch page shows "no subtitles yet".
    }
    const sub = dictSubset(dict, wordsOf(cues));
    for (const a of audioOf(sub.entries)) audio.add(a);
    await writeFile(path.join(out, 'dict', `${v.id}.json`), JSON.stringify(sub));
    try {
      await copyFile(path.join(src, 'explain', `${v.id}.vi.json`), path.join(out, 'explain', `${v.id}.json`));
    } catch {
      // Not generated for this video yet: AI explain says so.
    }
    videos++;
  }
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
  await prepare({ src, out: path.join(root, 'public/data'), log: console.log });
}
/* v8 ignore stop */
