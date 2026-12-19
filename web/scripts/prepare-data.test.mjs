import { mkdtemp, mkdir, readFile, writeFile, stat } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { audioOf, dictSubset, lemmaHits, normalizeWord, parseTiers, prepare, rankVocab, wordsOf } from './prepare-data.mjs';

const dict = {
  entries: {
    resource: { lemma: 'resource', audio_us: 'data/audio/v1/r/us.mp3', audio_uk: 'https://x/uk.mp3' },
    have: { lemma: 'have', audio_us: 'data/audio/v1/h/us.mp3' },
    lives: { lemma: 'lives' },
  },
  forms: { resources: 'resource', lives: 'life' },
};

describe('prepare-data helpers', () => {
  it('collects the words of the cues', () => {
    expect([...wordsOf([{ en: 'Singapore’s resources, — have' }, {}])]).toEqual(['singapore', 'resources', 'have']);
    expect(normalizeWord('“Don’t”')).toBe("don't");
  });

  it('keeps only the entries the video needs', () => {
    expect(dictSubset(dict, new Set(['resources', 'have', 'lives', 'unknown']))).toEqual({
      entries: { resource: dict.entries.resource, have: dict.entries.have, lives: dict.entries.lives },
      forms: { resources: 'resource' },
    });
    expect(dictSubset({}, new Set(['a']))).toEqual({ entries: {}, forms: {} });
    expect([...audioOf(dict.entries)]).toEqual(['data/audio/v1/r/us.mp3', 'data/audio/v1/h/us.mp3']);
  });
});

describe('vocab ranking', () => {
  it('reads the tiers file', () => {
    const t = parseTiers('# note\nignored\n[tier1]\nthe\nhave\n\n[tier2]\nhouse\nthe\n');
    expect([...t]).toEqual([
      ['the', 1],
      ['have', 1],
      ['house', 2],
    ]);
  });

  it('counts dictionary lemmas through their forms', () => {
    const sub = dictSubset(dict, new Set(['resources', 'have']));
    expect([...lemmaHits([{ en: 'Resources, resources — have x' }, {}], sub)]).toEqual([
      ['resource', 2],
      ['have', 1],
    ]);
  });

  it('ranks frequent, catalog-rare, non-basic plain words', () => {
    const tiers = new Map([
      ['have', 1],
      ['house', 2],
    ]);
    const hits = new Map([
      ['resource', 3],
      ['have', 9],
      ['house', 1],
      ['colony', 1],
      ['Singapore', 4],
      ['ok', 2],
      ['zeal', 1],
    ]);
    const df = new Map([
      ['resource', 1],
      ['house', 1],
      ['colony', 2],
    ]);
    expect(rankVocab(hits, df, 4, tiers)).toEqual([
      { lemma: 'resource', tier: 3, n: 3 },
      { lemma: 'house', tier: 2, n: 1 },
      { lemma: 'zeal', tier: 3, n: 1 },
      { lemma: 'colony', tier: 3, n: 1 },
    ]);
    expect(rankVocab(hits, df, 4, tiers, 1)).toHaveLength(1);
    // Equal scores: alphabetical, whatever the input order.
    const tie = new Map([
      ['ccc', 1],
      ['aaa', 1],
      ['bbb', 1],
    ]);
    expect(rankVocab(tie, new Map(), 4, new Map()).map((v) => v.lemma)).toEqual(['aaa', 'bbb', 'ccc']);
  });
});

describe('prepare', () => {
  it('writes per-video dictionaries, explanations and audio', async () => {
    const src = await mkdtemp(path.join(os.tmpdir(), 'st-src-'));
    const out = path.join(await mkdtemp(path.join(os.tmpdir(), 'st-out-')), 'data');
    await mkdir(path.join(src, 'subs'));
    await mkdir(path.join(src, 'explain'));
    await mkdir(path.join(src, 'audio/v1/r'), { recursive: true });
    await writeFile(path.join(src, 'catalog.json'), JSON.stringify({ videos: [{ id: 'aaaaaaaaaaa' }, { id: 'bbbbbbbbbbb' }, { id: 'bad' }] }));
    await writeFile(path.join(src, 'dict.vi.json'), JSON.stringify(dict));
    await writeFile(
      path.join(src, 'subs/aaaaaaaaaaa.vi.json'),
      JSON.stringify({ cues: [{ i: 1, s: 0.5, en: 'resources have', tr: 'tài nguyên' }, { i: 2, s: 2, en: 'no tr' }, { i: 3 }] }),
    );
    await writeFile(path.join(src, 'subs/bbbbbbbbbbb.vi.json'), JSON.stringify({}));
    await writeFile(path.join(src, 'explain/aaaaaaaaaaa.vi.json'), '{"items":[]}');
    await writeFile(path.join(src, 'audio/v1/r/us.mp3'), 'mp3');
    const tiersFile = path.join(src, 'basic.txt');
    await writeFile(tiersFile, '[tier1]\nhave\n');
    const log = vi.fn();
    expect(await prepare({ src, out, tiersFile, log })).toEqual({ videos: 2, audio: 2 });
    expect(JSON.parse(await readFile(path.join(out, 'dict/aaaaaaaaaaa.json'), 'utf8')).vocab).toEqual([{ lemma: 'resource', tier: 3, n: 1 }]);
    expect(JSON.parse(await readFile(path.join(out, 'dict/aaaaaaaaaaa.json'), 'utf8')).forms).toEqual({ resources: 'resource' });
    expect(JSON.parse(await readFile(path.join(out, 'dict/bbbbbbbbbbb.json'), 'utf8'))).toEqual({ entries: {}, forms: {}, vocab: [] });
    expect(await readFile(path.join(out, 'explain/aaaaaaaaaaa.json'), 'utf8')).toBe('{"items":[]}');
    expect(JSON.parse(await readFile(path.join(out, 'search.json'), 'utf8'))).toEqual({
      videos: [
        {
          id: 'aaaaaaaaaaa',
          cues: [
            [1, 0.5, 'resources have', 'tài nguyên'],
            [2, 2, 'no tr', ''],
          ],
        },
        { id: 'bbbbbbbbbbb', cues: [] },
      ],
      forms: { resources: 'resource' },
    });
    expect(JSON.parse(await readFile(path.join(out, 'subs/aaaaaaaaaaa.json'), 'utf8')).cues[0]).toEqual({
      i: 1,
      s: 0.5,
      en: 'resources have',
      tr: 'tài nguyên',
    });
    expect(JSON.parse(await readFile(path.join(out, 'subs/bbbbbbbbbbb.json'), 'utf8'))).toEqual({ cues: [] });
    expect(Object.keys(JSON.parse(await readFile(path.join(out, 'dict-all.json'), 'utf8')).entries)).toEqual(Object.keys(dict.entries));
    expect((await stat(path.join(out, 'audio/v1/r/us.mp3'))).size).toBe(3);
    expect(log).toHaveBeenCalledWith('missing audio data/audio/v1/h/us.mp3');
    expect(log).toHaveBeenLastCalledWith('prepared 2 videos, 2 dictionaries, 2 audio files');
    // No subtitles file at all, and the default logger.
    await writeFile(path.join(src, 'catalog.json'), JSON.stringify({ videos: [{ id: 'ccccccccccc' }] }));
    // The whole dictionary's audio is kept for the Words page.
    expect(await prepare({ src, out, tiersFile })).toEqual({ videos: 1, audio: 2 });
    await writeFile(path.join(src, 'catalog.json'), '{}');
    await writeFile(path.join(src, 'dict.vi.json'), '{}');
    expect(await prepare({ src, out, tiersFile })).toEqual({ videos: 0, audio: 0 });
    expect(JSON.parse(await readFile(path.join(out, 'dict-all.json'), 'utf8'))).toEqual({ entries: {}, forms: {} });
  });
});
