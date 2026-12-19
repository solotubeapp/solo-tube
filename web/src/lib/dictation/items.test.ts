// @vitest-environment node
import type { Cue } from '@/lib/catalog/types';
import { daySeed, dictationSources, hashString, itemKey, orderDictation, seeded, sentenceAt, sentencesFromCues, type DictationItem } from './items';

let n = 0;
/** Cues laid end to end from `at`, each `len` seconds. */
function cues(lines: (string | [string, number])[], at = 0, len = 2): Cue[] {
  let t = at;
  return lines.map((l) => {
    const [en, gap] = typeof l === 'string' ? [l, 0] : l;
    t += gap;
    const c = { i: n++, s: t, e: t + len, en, vi: en ? `vi ${en}` : '' };
    t += len;
    return c;
  });
}

const it_ = (videoId: string, cue: number, extra: Partial<DictationItem> = {}): DictationItem => ({
  videoId,
  videoTitle: '',
  cue,
  start: 0,
  end: 1,
  en: '',
  vi: '',
  fromSavedWord: false,
  ...extra,
});

describe('sentencesFromCues', () => {
  it('joins lines into sentences of a good length', () => {
    n = 0;
    const out = sentencesFromCues('v', 'Title', cues(['Trains here always leave', 'right on time.', 'Short one.', 'This one is fine too, really.']));
    expect(out.map((o) => o.en)).toEqual(['Trains here always leave right on time.', 'This one is fine too, really.']);
    expect(out[0]).toMatchObject({ videoId: 'v', videoTitle: 'Title', cue: 0, start: 0, end: 4, vi: 'vi Trains here always leave vi right on time.' });
    expect(itemKey(out[0]!)).toBe('v:0');
  });
  it('skips lines that start mid-sentence, noise, and too long or too slow groups', () => {
    n = 0;
    const out = sentencesFromCues(
      'v',
      '',
      cues([
        'and then we left the house.',
        'continuing without a capital',
        'We sing ♪ la la la today.',
        '',
        'one two three four five six seven eight nine ten eleven twelve',
        'thirteen fourteen fifteen sixteen seventeen',
        'Now a good sentence comes here.',
        'Slow line starts here',
        'and goes on',
        'and on',
        'and on',
        'and on forever.',
        'Then one with a gap',
        ['and it goes', 2],
        'continued from a dropped part.',
        'A last fine sentence for you.',
      ]),
    );
    expect(out.map((o) => o.en)).toEqual(['and then we left the house.', 'Now a good sentence comes here.', 'A last fine sentence for you.']);
  });
  it('drops sentences that are too quick', () => {
    n = 0;
    expect(sentencesFromCues('v', '', cues(['One two three four.'], 0, 0.5))).toEqual([]);
  });
  it('keeps a capitalised line after a pause as a new sentence', () => {
    n = 0;
    const out = sentencesFromCues('v', '', cues(['We started out', ['They said it works fine.', 2]]));
    expect(out.map((o) => o.en)).toEqual(['They said it works fine.']);
  });
});

describe('sentenceAt', () => {
  n = 0;
  const cs = cues(['We started out', 'early in the morning.', 'Ok then.', 'Hi there you.', ['Far away line here now.', 5]]);
  it('finds the whole sentence around a saved word', () => {
    expect(sentenceAt('v', 'T', cs, 2.2)).toMatchObject({ en: 'We started out early in the morning.', fromSavedWord: true });
  });
  it('falls back to the line alone (3 words is enough), or nothing', () => {
    expect(sentenceAt('v', 'T', cs, 6)).toMatchObject({ en: 'Hi there you.', fromSavedWord: true });
    expect(sentenceAt('v', 'T', cs, 4)).toBeNull();
    expect(sentenceAt('v', 'T', cs, 30)).toBeNull();
    expect(sentenceAt('v', 'T', [], 0)).toBeNull();
  });
});

describe('orderDictation', () => {
  it('saved first, then videos taken in turn, recent last, deduplicated and capped', () => {
    const saved = [it_('a', 1, { fromSavedWord: true })];
    const others = [it_('a', 1), it_('a', 2), it_('a', 3), it_('b', 1), it_('c', 1)];
    const out = orderDictation({ saved, others, recent: new Set(['b:1']), seed: 7 });
    expect(out[0]).toBe(saved[0]);
    expect(out.at(-1)!.videoId).toBe('b');
    expect(new Set(out.map(itemKey)).size).toBe(5);
    const again = orderDictation({ saved, others, recent: new Set(['b:1']), seed: 7 });
    expect(again.map(itemKey)).toEqual(out.map(itemKey));
    expect(orderDictation({ saved: [], others, recent: new Set(), seed: 1, max: 2 })).toHaveLength(2);
    expect(orderDictation({ saved: [], others: [], recent: new Set(), seed: 1 })).toEqual([]);
  });
  it('alternates between videos', () => {
    const others = [it_('a', 1), it_('a', 2), it_('b', 1), it_('b', 2)];
    const vids = orderDictation({ saved: [], others, recent: new Set(), seed: 3 }).map((i) => i.videoId);
    expect(vids).toEqual(['a', 'b', 'a', 'b']);
  });
});

describe('sources and seeds', () => {
  it('takes saved, watched, then library videos, six at most; or one video', () => {
    expect(dictationSources({ savedVideos: ['a', '', 'b'], watched: ['b', 'c'], library: ['d', 'e', 'f', 'g', 'h'] })).toEqual(['a', 'b', 'c', 'd', 'e', 'f']);
    expect(dictationSources({ only: 'z', savedVideos: ['a'], watched: [], library: [] })).toEqual(['z']);
  });
  it('seeds are stable per day and per video', () => {
    expect(daySeed('2026-12-19')).toBe(daySeed('2026-12-19'));
    expect(daySeed('2026-12-19')).not.toBe(daySeed('2026-12-20'));
    expect(daySeed('2026-12-19', 'v')).toBe(hashString('2026-12-19') + hashString('v'));
    const r = seeded(1);
    const a = [r(), r(), r()];
    expect(a.every((x) => x >= 0 && x < 1)).toBe(true);
    expect(seeded(1)()).toBe(a[0]);
  });
});
