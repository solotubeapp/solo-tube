import type { Library } from '@/lib/data/library';
import { channelsOf } from '@/lib/data/library';
import { clip, CUES, DICT, LIB, V1, V2, V3, V4 } from '@/test/fixtures';
import { toDict } from '@/lib/words/dict';
import { chipFrom, clipChipKey, clipChips, clipCues, clipKey, clipQueue, clipWords, cueWith, interleave, neighbours, videoOf } from './clips-logic';

const lib: Library = (() => {
  const videos = [V1, V2, V3, V4];
  const clips = [
    clip('a1', V1.id, { cefr: 'B2+' }),
    clip('a2', V1.id, { cefr: 'B2+' }),
    clip('b1', V2.id, { cefr: '' }),
    clip('c1', V3.id, { cefr: 'A2' }),
    clip('d1', V4.id, { cefr: 'C1' }),
  ];
  return { videos, clips, channels: channelsOf(videos, clips) };
})();

describe('clips logic', () => {
  it('lists chips: fixed ones, a linked channel, the topics with clips', () => {
    const chips = clipChips(lib, null);
    expect(chips.filter((c) => c.kind === 'topic').map(clipChipKey)).toEqual(['topic:business', 'topic:tech', 'topic:science', 'topic:travel']);
    expect(chips.slice(0, 3).map(clipChipKey)).toEqual(['forYou', 'level', 'following']);
    expect(clipChips(lib, 'ch2').map(clipChipKey)).toContain('channel:ch2');
    expect(clipChips(lib, 'nope').map(clipChipKey)).not.toContain('channel:nope');
  });

  it('picks the chip a link asks for', () => {
    const chips = clipChips(lib, 'ch2');
    expect(chipFrom(chips, 'level', null)).toEqual({ kind: 'level' });
    expect(chipFrom(chips, null, 'ch2')).toEqual({ kind: 'channel', id: 'ch2' });
    expect(chipFrom(chips, 'bogus', null)).toEqual({ kind: 'forYou' });
  });

  it('interleaves clips across videos', () => {
    expect(interleave(lib.clips).map((c) => c.id)).toEqual(['a1', 'b1', 'c1', 'd1', 'a2']);
  });

  it('builds the queue per chip', () => {
    const o = { level: 'B2' as const, follows: ['ch2'] };
    // For you: at your level (b1 uses the video's B2), a little challenge (B2+), easy, hard.
    expect(clipQueue(lib, { kind: 'forYou' }, o).map((c) => c.id)).toEqual(['b1', 'a1', 'a2', 'c1', 'd1']);
    expect(clipQueue(lib, { kind: 'level' }, o).map((c) => c.id)).toEqual(['a1', 'b1', 'a2']);
    expect(clipQueue(lib, { kind: 'following' }, o).map((c) => c.id)).toEqual(['b1']);
    expect(clipQueue(lib, { kind: 'channel', id: 'ch1' }, o).map((c) => c.id)).toEqual(['a1', 'a2', 'c1', 'd1']);
    const topic = clipChips(lib, null).find((c) => c.kind === 'topic')!;
    expect(clipQueue(lib, topic, o).length).toBeGreaterThan(0);
    expect(clipQueue(lib, { kind: 'topic', slug: 'nope' }, o)).toEqual([]);
  });

  it('finds neighbours in the queue', () => {
    const q = LIB.clips;
    expect(neighbours(q, 'k1')).toEqual({ prev: null, next: q[1] });
    expect(neighbours(q, 'k4')).toEqual({ prev: q[2], next: null });
    expect(neighbours(q, 'zz')).toEqual({ prev: null, next: q[0] });
    expect(neighbours([], 'zz')).toEqual({ prev: null, next: null });
  });

  it('cuts the clip’s lines and finds its words', () => {
    const k = clip('x', V1.id, { firstCue: 2, lastCue: 4 });
    const cues = clipCues(CUES, k);
    expect(cues.map((c) => c.i)).toEqual([2, 3, 4]);
    expect(clipWords(DICT, cues, 'B2')).toEqual(['resource', 'tiny', 'natural', 'drive']);
    expect(clipWords(DICT, cues, 'B2', 2)).toEqual(['resource', 'tiny']);
    expect(clipWords(toDict({}), cues, 'B2')).toEqual([]);
    expect(cueWith(DICT, cues, 'resource')!.i).toBe(3);
    expect(cueWith(DICT, cues, 'country')).toBeNull();
  });

  it('reads ↑ / ↓ unless a field, dialog or slider has them', () => {
    const k = (key: string, o = {}) => ({ key, ctrlKey: false, metaKey: false, altKey: false, ...o });
    expect(clipKey(k('ArrowUp'), document.body)).toBe('prev');
    expect(clipKey(k('ArrowDown'), null)).toBe('next');
    expect(clipKey(k('ArrowLeft'), null)).toBeNull();
    expect(clipKey(k('ArrowUp', { metaKey: true }), null)).toBeNull();
    const slider = document.createElement('div');
    slider.setAttribute('role', 'slider');
    expect(clipKey(k('ArrowUp'), slider)).toBeNull();
  });

  it('finds a clip’s video', () => {
    expect(videoOf(LIB, LIB.clips[3]!)).toBe(V2);
  });
});
