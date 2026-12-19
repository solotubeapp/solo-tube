import { mkdtemp, mkdir, readFile, writeFile, stat } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { audioOf, dictSubset, normalizeWord, prepare, wordsOf } from './prepare-data.mjs';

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

describe('prepare', () => {
  it('writes per-video dictionaries, explanations and audio', async () => {
    const src = await mkdtemp(path.join(os.tmpdir(), 'st-src-'));
    const out = path.join(await mkdtemp(path.join(os.tmpdir(), 'st-out-')), 'data');
    await mkdir(path.join(src, 'subs'));
    await mkdir(path.join(src, 'explain'));
    await mkdir(path.join(src, 'audio/v1/r'), { recursive: true });
    await writeFile(path.join(src, 'catalog.json'), JSON.stringify({ videos: [{ id: 'aaaaaaaaaaa' }, { id: 'bbbbbbbbbbb' }, { id: 'bad' }] }));
    await writeFile(path.join(src, 'dict.vi.json'), JSON.stringify(dict));
    await writeFile(path.join(src, 'subs/aaaaaaaaaaa.vi.json'), JSON.stringify({ cues: [{ en: 'resources have' }] }));
    await writeFile(path.join(src, 'subs/bbbbbbbbbbb.vi.json'), JSON.stringify({}));
    await writeFile(path.join(src, 'explain/aaaaaaaaaaa.vi.json'), '{"items":[]}');
    await writeFile(path.join(src, 'audio/v1/r/us.mp3'), 'mp3');
    const log = vi.fn();
    expect(await prepare({ src, out, log })).toEqual({ videos: 2, audio: 2 });
    expect(JSON.parse(await readFile(path.join(out, 'dict/aaaaaaaaaaa.json'), 'utf8')).forms).toEqual({ resources: 'resource' });
    expect(JSON.parse(await readFile(path.join(out, 'dict/bbbbbbbbbbb.json'), 'utf8'))).toEqual({ entries: {}, forms: {} });
    expect(await readFile(path.join(out, 'explain/aaaaaaaaaaa.json'), 'utf8')).toBe('{"items":[]}');
    expect((await stat(path.join(out, 'audio/v1/r/us.mp3'))).size).toBe(3);
    expect(log).toHaveBeenCalledWith('missing audio data/audio/v1/h/us.mp3');
    expect(log).toHaveBeenLastCalledWith('prepared 2 videos, 2 dictionaries, 2 audio files');
    // No subtitles file at all, and the default logger.
    await writeFile(path.join(src, 'catalog.json'), JSON.stringify({ videos: [{ id: 'ccccccccccc' }] }));
    expect(await prepare({ src, out })).toEqual({ videos: 1, audio: 0 });
    await writeFile(path.join(src, 'catalog.json'), '{}');
    expect(await prepare({ src, out })).toEqual({ videos: 0, audio: 0 });
  });
});
