#!/usr/bin/env node
// Content data shipped to learners: subtitles and the dictionary. Catches bugs that past QA
// rounds found by hand (bug catalog C15): a zero-length or doubled cue (the transcript showed
// one time twice), cues out of order or overlapping, a missing translation, too many long
// lines; a dictionary key that is not its lemma (a contraction overwrote "you"), a form that
// points nowhere, a missing audio file, an acronym in lower case ("gdp"), the pronoun "i".
// Problems listed in qa/known-issues.json (app "data", step "data-lint") are reported, not failed.
// Usage: node tools/ci/data-lint.mjs <data dir>...   (each dir holds subs/ and dict*.json)
import fs from 'node:fs';
import path from 'node:path';
import { knownEntry, loadKnown } from '../../qa/known.mjs';

/** Share of English lines over 45 characters that fails a video (the cutter aims at ~2 %). */
export const LONG_MAX = 0.05;
export const LONG_CHARS = 45;

/** Problems in one video's cues ({ i, s, e, en, tr }). */
export function lintCues(name, cues) {
  const out = [];
  if (!Array.isArray(cues) || cues.length === 0) return [`${name}: no cues`];
  let long = 0;
  cues.forEach((c, k) => {
    const at = `${name} cue ${c.i ?? k + 1}`;
    if (c.i !== k + 1) out.push(`${at}: numbered ${c.i}, expected ${k + 1}`);
    if (!(c.e > c.s)) out.push(`${at}: ends at ${c.e}s, not after it starts (${c.s}s)`);
    if (!c.en?.trim()) out.push(`${at}: no English text`);
    if (!c.tr?.trim()) out.push(`${at}: no translation`);
    if ((c.en ?? '').length > LONG_CHARS) long++;
    const prev = cues[k - 1];
    if (prev && c.s < prev.e - 0.01) out.push(`${at}: starts at ${c.s}s, before the previous cue ends (${prev.e}s)`);
  });
  if (long / cues.length > LONG_MAX) out.push(`${name}: ${((100 * long) / cues.length).toFixed(1)}% of lines are over ${LONG_CHARS} characters (max ${LONG_MAX * 100}%)`);
  return out;
}

// The IPA of each letter's name, without stress or length marks.
const LETTER = {
  a: ['eɪ'], b: ['bi'], c: ['si'], d: ['di'], e: ['i'], f: ['ɛf', 'ef'], g: ['dʒi'], h: ['eɪtʃ'], i: ['aɪ'], j: ['dʒeɪ'],
  k: ['keɪ'], l: ['ɛl', 'el'], m: ['ɛm', 'em'], n: ['ɛn', 'en'], o: ['oʊ', 'əʊ'], p: ['pi'], q: ['kju'], r: ['ɑr', 'ɑɹ', 'ɑ'],
  s: ['ɛs', 'es'], t: ['ti'], u: ['ju'], v: ['vi'], w: ['dʌbəlju', 'dʌbəlju'], x: ['ɛks', 'eks'], y: ['waɪ'], z: ['zi', 'zɛd', 'zed'],
};
const bare = (ipa) => ipa.replace(/[/ˈˌː.\s-]/g, '');

/** True when the word is said letter by letter (an initialism such as GDP, CEO, TV). */
export function spelledOut(word, ipa) {
  if (!/^[a-z]{2,5}$/i.test(word) || !ipa) return false;
  const want = bare(ipa);
  const go = (i, at) => i === word.length ? at === want.length : LETTER[word[i].toLowerCase()].some((n) => want.startsWith(n, at) && go(i + 1, at + n.length));
  return go(0, 0);
}

/**
 * Problems in a dictionary ({ entries: {key: entry}, forms: {form: key} }). `hasFile(rel)`
 * says whether an audio path (as the entry writes it) exists.
 */
export function lintDict(name, dict, hasFile) {
  const out = [];
  const entries = dict?.entries ?? {};
  for (const [key, e] of Object.entries(entries)) {
    const at = `${name} "${key}"`;
    if (e.lemma !== key) out.push(`${at}: lemma is "${e.lemma}" (one entry overwrote another)`);
    if (!e.meaning?.trim()) out.push(`${at}: no meaning`);
    for (const k of ['audio_us', 'audio_uk', 'audio_us_slow', 'audio_uk_slow']) if (e[k] && !hasFile(e[k])) out.push(`${at}: ${k} file ${e[k]} is missing`);
    if (key === 'i' && /pronoun/.test(e.pos ?? '')) out.push(`${at}: the pronoun is written "I"`);
    else if (key !== key.toUpperCase() && spelledOut(key, e.ipa_us)) out.push(`${at}: said letter by letter, so written in capitals ("${key.toUpperCase()}")`);
  }
  for (const [form, key] of Object.entries(dict?.forms ?? {})) if (!(key in entries)) out.push(`${name} form "${form}": points to "${key}", which is not in the dictionary`);
  return out;
}

/** Splits problems into new ones and known ones (qa/known-issues.json). */
export function triage(problems, known) {
  const fresh = [];
  const old = [];
  for (const p of problems) (knownEntry(known, { app: 'data', device: '*', step: 'data-lint', problem: p }) ? old : fresh).push(p);
  return { fresh, old };
}

/** Every problem in a data dir (subs/*.json, dict*.json; audio paths are relative to its parent). */
export function lintDir(dir) {
  const out = [];
  const read = (f) => JSON.parse(fs.readFileSync(f, 'utf8'));
  const subs = path.join(dir, 'subs');
  if (fs.existsSync(subs))
    for (const f of fs.readdirSync(subs).filter((n) => n.endsWith('.json')).sort()) {
      const d = read(path.join(subs, f));
      out.push(...lintCues(`${dir}/subs/${f}`, Array.isArray(d) ? d : d.cues));
    }
  const root = path.dirname(dir);
  for (const f of fs.readdirSync(dir).filter((n) => /^dict.*\.json$/.test(n)).sort())
    out.push(...lintDict(`${dir}/${f}`, read(path.join(dir, f)), (rel) => fs.existsSync(path.join(root, rel))));
  return out;
}

/* c8 ignore start -- the command line; the checks above are unit tested */
if (import.meta.url === `file://${process.argv[1]}`) {
  const dirs = process.argv.slice(2);
  const { fresh, old } = triage(dirs.flatMap(lintDir), loadKnown());
  for (const p of old) console.log(`known: ${p}`);
  for (const p of fresh) console.log(`::error::${p}`);
  console.log(`${dirs.join(', ')}: ${fresh.length} problem(s), ${old.length} known`);
  process.exit(fresh.length ? 1 : 0);
}
/* c8 ignore stop */
