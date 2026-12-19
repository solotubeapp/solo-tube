import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { lintCues, lintDict, lintDir, spelledOut, triage } from './data-lint.mjs';

const cue = (i, s, e, en = 'Hello there', tr = 'Xin chào') => ({ i, s, e, en, tr });

test('clean cues pass', () => {
  assert.deepEqual(lintCues('v', [cue(1, 0, 1), cue(2, 1, 2)]), []);
});

test('zero-length, overlapping, misnumbered and untranslated cues fail', () => {
  const p = lintCues('v', [cue(1, 0, 2), cue(2, 1.5, 1.5), cue(4, 3, 4, ' ', '')]).join('\n');
  assert.match(p, /cue 2: ends at 1\.5s, not after it starts/);
  assert.match(p, /cue 2: starts at 1\.5s, before the previous cue ends \(2s\)/);
  assert.match(p, /cue 4: numbered 4, expected 3/);
  assert.match(p, /cue 4: no English text/);
  assert.match(p, /cue 4: no translation/);
  assert.deepEqual(lintCues('v', []), ['v: no cues']);
});

test('too many long lines fail', () => {
  const long = 'x'.repeat(46);
  const cues = Array.from({ length: 20 }, (_, k) => cue(k + 1, k, k + 1, k < 2 ? long : 'short'));
  assert.match(lintCues('v', cues).join('\n'), /10\.0% of lines are over 45 characters/);
  cues[1].en = 'short';
  assert.deepEqual(lintCues('v', cues), []);
});

test('initialisms are told from words by their IPA', () => {
  assert.ok(spelledOut('gdp', '/ˌdʒiːdiːˈpiː/'));
  assert.ok(spelledOut('usb', '/ˌjuːɛsˈbiː/'));
  assert.ok(spelledOut('ok', '/ˌoʊˈkeɪ/'));
  assert.ok(!spelledOut('cat', '/kæt/'));
  assert.ok(!spelledOut('go', '/ɡoʊ/'));
  assert.ok(!spelledOut('international', '/x/'));
  assert.ok(!spelledOut('ab', undefined));
});

test('dictionary: keys are lemmas, forms resolve, audio exists, capitals where due', () => {
  const ok = { lemma: 'cat', meaning: 'con mèo', ipa_us: '/kæt/', audio_us: 'a/cat.mp3' };
  const dict = {
    entries: {
      cat: ok,
      you: { lemma: "you're", meaning: 'bạn' },
      gdp: { lemma: 'gdp', meaning: 'GDP', ipa_us: '/ˌdʒiːdiːˈpiː/' },
      GDP: { lemma: 'GDP', meaning: 'GDP', ipa_us: '/ˌdʒiːdiːˈpiː/' },
      i: { lemma: 'i', meaning: 'tôi', pos: 'pronoun' },
      dog: { lemma: 'dog', meaning: '', audio_uk: 'a/dog.mp3' },
    },
    forms: { cats: 'cat', went: 'go' },
  };
  const p = lintDict('d', dict, (rel) => rel === 'a/cat.mp3').join('\n');
  assert.match(p, /"you": lemma is "you're"/);
  assert.match(p, /"gdp": said letter by letter, so written in capitals \("GDP"\)/);
  assert.doesNotMatch(p, /"GDP": said/);
  assert.match(p, /"i": the pronoun is written "I"/);
  assert.match(p, /"dog": no meaning/);
  assert.match(p, /"dog": audio_uk file a\/dog\.mp3 is missing/);
  assert.match(p, /form "went": points to "go"/);
  assert.doesNotMatch(p, /"cat"/);
  assert.deepEqual(lintDict('d', {}, () => true), []);
});

test('known problems are reported apart', () => {
  const known = [{ app: 'data', device: '*', step: 'data-lint', problem: 'gdp', why: 'w' }];
  assert.deepEqual(triage(['d "gdp": x', 'd "usb": x'], known), { fresh: ['d "usb": x'], old: ['d "gdp": x'] });
});

test('a data dir: subs and every dict*.json, audio next to the dir', () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'dl-'));
  const dir = path.join(root, 'data');
  fs.mkdirSync(path.join(dir, 'subs'), { recursive: true });
  fs.writeFileSync(path.join(dir, 'subs', 'v.json'), JSON.stringify({ cues: [cue(1, 0, 0)] }));
  fs.writeFileSync(path.join(dir, 'subs', 'w.json'), JSON.stringify([cue(1, 0, 1)]));
  fs.writeFileSync(path.join(dir, 'subs', 'notes.txt'), 'x');
  fs.writeFileSync(path.join(dir, 'dict.vi.json'), JSON.stringify({ entries: { cat: { lemma: 'cat', meaning: 'm', audio_us: 'data/a.mp3' } }, forms: {} }));
  fs.writeFileSync(path.join(dir, 'other.json'), '{}');
  const p = lintDir(dir).join('\n');
  assert.match(p, /subs\/v\.json cue 1: ends at 0s/);
  assert.match(p, /audio_us file data\/a\.mp3 is missing/);
  fs.writeFileSync(path.join(dir, 'a.mp3'), '');
  assert.deepEqual(lintDir(dir).filter((x) => /audio/.test(x)), []);
  fs.rmSync(path.join(dir, 'subs'), { recursive: true });
  assert.deepEqual(lintDir(dir).filter((x) => /subs/.test(x)), []);
});
