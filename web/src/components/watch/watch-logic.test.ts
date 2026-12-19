import { CUES, DICT, LIB, V1, V2, V3, V4, video } from '@/test/fixtures';
import {
  linkParts,
  alsoAt,
  cuesWith,
  keyAction,
  levelBars,
  newWordsFor,
  nextVideo,
  placeWordCard,
  rankedVideos,
  shortGloss,
  untilMidnight,
  upNext,
} from './watch-logic';

describe('Up next', () => {
  it('ranks other videos by fit, then shared topic, then catalog order', () => {
    expect(rankedVideos(LIB.videos, V1, 'B2').map((v) => v.id)).toEqual([V2.id, V3.id, V4.id]);
    // At A2: V3 fits; V2 (B2) and V4 (C1) are both big challenges, in catalog order.
    expect(rankedVideos(LIB.videos, V1, 'A2').map((v) => v.id)).toEqual([V3.id, V2.id, V4.id]);
    const same = video('eeeeeeeeeee', { cefr: 'C1', topicIds: [5] });
    expect(rankedVideos([V4, same], V1, 'B2').map((v) => v.id)).toEqual([same.id, V4.id]);
  });

  it('starts "All" with two clips from this video, then videos', () => {
    const all = upNext(LIB, V1, 'B2', 'all');
    expect(all.map((x) => (x.kind === 'clip' ? x.clip.id : x.video.id))).toEqual(['k1', 'k2', V2.id, V3.id, V4.id]);
    expect(all[0]).toMatchObject({ kind: 'clip', video: V1 });
  });

  it('filters by level, channel and clips', () => {
    expect(upNext(LIB, V1, 'B2', 'level').map((x) => x.kind === 'video' && x.video.id)).toEqual([V2.id]);
    expect(upNext(LIB, V1, 'B2', 'channel').map((x) => (x.kind === 'clip' ? x.clip.id : x.video.id))).toEqual([V3.id, V4.id, 'k1', 'k2', 'k3']);
    // A channel with only this video still lists its clips.
    expect(upNext({ ...LIB, videos: [V1, V2] }, V1, 'B2', 'channel').map((x) => x.kind)).toEqual(['clip', 'clip', 'clip']);
    expect(upNext(LIB, V1, 'B2', 'clips').map((x) => x.kind === 'clip' && x.clip.id)).toEqual(['k1', 'k2', 'k3', 'k4']);
    const orphan = { ...LIB, clips: [...LIB.clips, { ...LIB.clips[0]!, id: 'gone', videoId: 'zzzzzzzzzzz' }] };
    expect(upNext(orphan, V1, 'B2', 'clips')).toHaveLength(4);
  });

  it('picks the next video for autoplay', () => {
    expect(nextVideo(LIB, V1, 'B2')?.id).toBe(V2.id);
    expect(nextVideo({ ...LIB, videos: [V1] }, V1, 'B2')).toBeNull();
  });
});

describe('level and words', () => {
  it('fills the level meter', () => {
    expect([levelBars(0), levelBars(6.6), levelBars(12)]).toEqual([1, 7, 10]);
  });

  it('keeps new words for the level, minus saved ones', () => {
    expect(newWordsFor(DICT.vocab, 'B2', new Set(['tiny'])).map((w) => w.lemma)).toEqual(['resource', 'natural', 'drive']);
    expect(newWordsFor(DICT.vocab, 'A2', new Set(), 2).map((w) => w.lemma)).toEqual(['resource', 'country']);
  });

  it('shortens glosses for chips', () => {
    expect(shortGloss(' ngân sách; dự toán ')).toBe('ngân sách');
    expect(shortGloss('a, b')).toBe('a');
    expect(shortGloss('nhà ở (nói chung)')).toBe('nhà ở');
    expect(shortGloss('x'.repeat(30))).toBe(`${'x'.repeat(27)}…`);
    expect(shortGloss(';x')).toBe(';x');
  });

  it('finds the sentences that say a word', () => {
    expect(cuesWith(CUES, DICT, 'tiny')).toEqual([0, 1, 3]);
    expect(cuesWith(CUES, DICT, 'resource')).toEqual([2, 3]);
    expect(alsoAt(CUES, DICT, 'tiny', 1)).toBe(0);
    expect(alsoAt(CUES, DICT, 'tiny', 0)).toBe(1);
    expect(alsoAt(CUES, DICT, 'country', 0)).toBeNull();
  });
});

describe('keyboard', () => {
  const key = (k: string, o: Partial<KeyboardEvent> = {}) => ({ key: k, ctrlKey: false, metaKey: false, altKey: false, ...o });
  const el = (html: string) => {
    document.body.innerHTML = html;
    return document.body.querySelector('#t');
  };

  it('maps keys to actions', () => {
    const map = Object.fromEntries(
      [' ', 'k', 'K', 'ArrowLeft', 'ArrowRight', 'r', 'a', '[', ']', 'e', 'v', 's', 'Escape', 'f', 't', 'm', 'c', '?'].map((k) => [
        k,
        keyAction(key(k), document.body),
      ]),
    );
    expect(map).toEqual({
      ' ': 'play',
      k: 'play',
      K: 'play',
      ArrowLeft: 'prev',
      ArrowRight: 'next',
      r: 'loop',
      a: 'autoPause',
      '[': 'slower',
      ']': 'faster',
      e: 'en',
      v: 'vi',
      s: 'save',
      Escape: 'close',
      f: 'full',
      t: 'theater',
      m: 'mute',
      c: 'captions',
      '?': 'help',
    });
    expect(keyAction(key('x'), null)).toBeNull();
  });

  it('leaves modifier keys, typing, modals and native controls alone', () => {
    expect(keyAction(key('k', { metaKey: true }), null)).toBeNull();
    expect(keyAction(key('k', { ctrlKey: true }), null)).toBeNull();
    expect(keyAction(key('k', { altKey: true }), null)).toBeNull();
    expect(keyAction(key('k'), el('<input id="t">'))).toBeNull();
    expect(keyAction(key('k'), el('<div contenteditable="true"><b id="t">x</b></div>'))).toBeNull();
    expect(keyAction(key('k'), el('<div aria-modal="true"><button id="t">x</button></div>'))).toBeNull();
    expect(keyAction(key(' '), el('<button id="t">x</button>'))).toBeNull();
    expect(keyAction(key('k'), el('<button id="t">x</button>'))).toBe('play');
    expect(keyAction(key('ArrowLeft'), el('<div role="slider" id="t"></div>'))).toBeNull();
    expect(keyAction(key('ArrowRight'), el('<div role="tablist"><button id="t"></button></div>'))).toBeNull();
    expect(keyAction(key(' '), el('<div id="t"></div>'))).toBe('play');
  });
});

describe('word card placement', () => {
  const card = { width: 328, height: 300 };

  it('docks inside a wide player above the captions, with an arrow when it can point at the word', () => {
    const p = placeWordCard({
      player: { left: 24, top: 80, width: 966, height: 543 },
      word: { left: 820, top: 500, width: 60, height: 30 },
      captionsTop: 490,
      viewport: 1440,
      card,
    });
    expect(p).toEqual({ left: 24 + 966 - 16 - 328, top: 490 - 14 - 300, arrow: 'down', arrowX: 850 - 646 });
    // Scrolled down: the card stays below the top bar and above the bottom edge.
    const scrolled = placeWordCard({
      player: { left: 24, top: -200, width: 966, height: 543 },
      word: { left: 820, top: 220, width: 60, height: 30 },
      captionsTop: 210,
      viewport: 1440,
      card,
      band: { top: 64, bottom: 888 },
    });
    expect(scrolled).toMatchObject({ top: 64, arrow: null });
    const low = placeWordCard({
      player: { left: 0, top: 500, width: 700, height: 394 },
      word: { left: 300, top: 850, width: 60, height: 30 },
      captionsTop: 840,
      viewport: 800,
      card,
      band: { top: 64, bottom: 1000 },
    });
    expect(low).toMatchObject({ top: 700, arrow: null, maxHeight: 936 });
    // A short window: the card never reaches past the bottom (it scrolls inside).
    const short = placeWordCard({
      player: { left: 300, top: 80, width: 428, height: 241 },
      word: { left: 400, top: 260, width: 60, height: 30 },
      captionsTop: 250,
      viewport: 1470,
      card: { width: 328, height: 350 },
      band: { top: 64, bottom: 365 },
    });
    expect(short).toMatchObject({ top: 64, maxHeight: 301 });
    // Full screen on a narrow screen: above the captions by the word, never under the video.
    const full = placeWordCard({
      player: { left: 0, top: 0, width: 600, height: 960 },
      word: { left: 500, top: 700, width: 60, height: 30 },
      captionsTop: 690,
      viewport: 600,
      card,
      band: { top: 64, bottom: 948 },
      full: true,
    });
    expect(full).toEqual({ left: 600 - 8 - 328, top: 690 - 14 - 300, arrow: 'down', arrowX: 530 - 264, maxHeight: 668 });
    // Little room above the captions: the card shrinks (scrolls inside) and stays off the word.
    const cramped = placeWordCard({
      player: { left: 0, top: 0, width: 280, height: 650 },
      word: { left: 10, top: 200, width: 40, height: 30 },
      captionsTop: 190,
      viewport: 280,
      card,
      full: true,
    });
    expect(cramped).toMatchObject({ left: 8, top: 8, arrow: null, maxHeight: 168 });
    const fits = placeWordCard({
      player: { left: 24, top: 80, width: 966, height: 543 },
      word: { left: 820, top: 500, width: 60, height: 30 },
      captionsTop: 490,
      viewport: 1440,
      card,
      band: { top: 64, bottom: 888 },
    });
    expect(fits).toEqual({ ...p, maxHeight: 824 });
    const far = placeWordCard({
      player: { left: 24, top: 80, width: 966, height: 543 },
      word: { left: 100, top: 500, width: 60, height: 30 },
      captionsTop: 490,
      viewport: 1440,
      card,
    });
    expect(far.arrow).toBeNull();
    const tall = placeWordCard({
      player: { left: 0, top: 0, width: 900, height: 300 },
      word: { left: 700, top: 250, width: 40, height: 20 },
      captionsTop: 240,
      viewport: 1440,
      card,
    });
    expect(tall).toMatchObject({ top: 16, arrow: null });
  });

  it('goes beside a narrower player from 1000 px, under it below', () => {
    expect(
      placeWordCard({
        player: { left: 24, top: 80, width: 760, height: 428 },
        word: { left: 300, top: 400, width: 40, height: 20 },
        captionsTop: 380,
        viewport: 1180,
        card,
      }),
    ).toEqual({
      left: 24 + 760 + 12,
      top: 80,
      arrow: null,
      arrowX: 0,
    });
    expect(
      placeWordCard({
        player: { left: 24, top: 80, width: 772, height: 434 },
        word: { left: 300, top: 400, width: 40, height: 20 },
        captionsTop: 380,
        viewport: 820,
        card,
      }),
    ).toEqual({
      left: 156,
      top: 80 + 434 + 10,
      arrow: 'up',
      arrowX: 164,
    });
    expect(
      placeWordCard({
        player: { left: 0, top: 0, width: 760, height: 428 },
        word: { left: 0, top: 400, width: 20, height: 20 },
        captionsTop: 380,
        viewport: 760,
        card,
      }).left,
    ).toBe(16);
    expect(
      placeWordCard({
        player: { left: 0, top: 0, width: 760, height: 428 },
        word: { left: 740, top: 400, width: 20, height: 20 },
        captionsTop: 380,
        viewport: 760,
        card,
      }).left,
    ).toBe(760 - 16 - 328);
  });
});

it('counts the time to midnight', () => {
  expect(untilMidnight(new Date(2026, 11, 19, 18, 48, 0))).toEqual({ h: 5, m: 12 });
  expect(untilMidnight(new Date(2026, 11, 19, 23, 59, 59))).toEqual({ h: 0, m: 1 });
});

describe('linkParts', () => {
  it('finds web links, leaving sentence punctuation out', () => {
    expect(linkParts('Read https://example.com/a?b=1. And http://x.io)')).toEqual([
      { text: 'Read ' },
      { text: 'https://example.com/a?b=1', href: 'https://example.com/a?b=1' },
      { text: '. And ' },
      { text: 'http://x.io', href: 'http://x.io' },
      { text: ')' },
    ]);
    expect(linkParts('no links')).toEqual([{ text: 'no links' }]);
    expect(linkParts('https://a.b')).toEqual([{ text: 'https://a.b', href: 'https://a.b' }]);
  });
});
