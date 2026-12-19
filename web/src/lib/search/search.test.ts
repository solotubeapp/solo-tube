import { channelsOf, type Library } from '@/lib/data/library';
import { clip, video } from '@/test/fixtures';
import { didYouMean, distance, highlight, queryTerms, searchLibrary, toSearchIndex, tryTerms, wordsIn, type SearchOptions } from './search';

const A = video('aaaaaaaaaaa', {
  title: 'Productivity tips | Long-Lasting',
  cefr: 'B2',
  durationSec: 838,
  publishedAt: '2021-05-01',
  channel: { id: 'ch1', title: 'Ali Abdaal', thumbnailUrl: '' },
});
const B = video('bbbbbbbbbbb', {
  title: 'Why Singapore is rich',
  cefr: 'C1',
  durationSec: 398,
  topicIds: [9],
  publishedAt: '2019-01-01',
  channel: { id: 'ch2', title: 'CNBC', thumbnailUrl: '' },
});
const C = video('ccccccccccc', {
  title: 'Phones in 2026',
  cefr: 'A2',
  durationSec: 1500,
  topicIds: [2],
  publishedAt: '2026-01-01',
  channel: { id: 'ch3', title: 'Tech Talk', thumbnailUrl: '' },
});
const clips = [
  clip('k1', A.id, { firstCue: 1, lastCue: 2, title: 'The secret' }),
  clip('k2', B.id, { firstCue: 3, lastCue: 3, title: 'Natural resources', start: 5 }),
  clip('k3', B.id, { firstCue: 1, lastCue: 1, title: 'Port city', start: 1 }),
];
const LIB: Library = { videos: [A, B, C], clips, channels: channelsOf([A, B, C], clips) };

const INDEX = toSearchIndex({
  videos: [
    {
      id: A.id,
      cues: [
        [1, 0, 'The truth about productivity is simple', 'Sự thật về năng suất'],
        [2, 3, 'Productivity, focus and resources', ''],
        [3, 6, 'Thanks'],
        [4, 9, 'cat cut cut'],
      ],
    },
    {
      id: B.id,
      cues: [
        [1, 0, 'A tiny port with no natural resources', 'Một cảng nhỏ'],
        [2, 4, "Singapore's resource is location", 'x'],
        [3, 8, 'Resources matter', 'y'],
      ],
    },
    { id: 'zzzzzzzzzzz', cues: [[1, 0, 'A video not in the library about productivity', '']] },
    { id: 7, cues: 'bad' },
    'junk',
  ],
  forms: { resources: 'resource', bad: 3 },
});
const O: SearchOptions = { level: 'B2', levelFilter: 'any', length: 'any', sort: 'relevance' };

describe('search index and words', () => {
  it('reads the index safely', () => {
    expect(toSearchIndex(null)).toEqual({ videos: [], forms: {} });
    expect(toSearchIndex({ videos: [{ id: 'x', cues: [[null, null, 'Hi']] }] }).videos[0]!.cues[0]).toEqual({ i: 0, s: 0, en: 'Hi', vi: '' });
    expect(INDEX.videos).toHaveLength(4);
    expect(INDEX.forms).toEqual({ resources: 'resource' });
  });

  it('splits words on hyphens, keeps apostrophes, normalises', () => {
    expect(wordsIn("Long-Lasting Singapore's").map((w) => w.key)).toEqual(['long', 'lasting', 'singapore']);
    expect(queryTerms('  Focus  focus RESOURCES ')).toEqual(['focus', 'resources']);
    expect(queryTerms('a b c d e f g h i j')).toHaveLength(8);
  });
});

describe('searchLibrary', () => {
  it('finds nothing for an empty query', () => {
    expect(searchLibrary(LIB, INDEX, ' ?! ', O)).toEqual({ terms: [], match: 'all', videos: [], channels: [], clips: [], word: null });
  });

  it('ranks title matches first and finds every form of a word', () => {
    const r = searchLibrary(LIB, INDEX, 'resources', O);
    expect(r.videos.map((h) => h.video.id)).toEqual([B.id, A.id]);
    expect(r.videos[0]!.count).toBe(3);
    expect(r.videos[0]!.line).toEqual({ i: 1, s: 0, en: 'A tiny port with no natural resources', vi: 'Một cảng nhỏ' });
    expect(r.word).toEqual({ lemma: 'resource', videoId: A.id, count: 4, videos: 2, clips: 3 });
    expect(r.clips.map((c) => c.id)).toEqual(['k3', 'k2', 'k1']);
    expect(r.channels).toEqual([]);
  });

  it('matches titles, channels and topics, and lists the channels', () => {
    const r = searchLibrary(LIB, INDEX, 'productivity', O);
    expect(r.videos.map((h) => h.video.id)).toEqual([A.id]);
    expect(r.channels.map((c) => c.id)).toEqual(['ch1']);
    // Its only matching video is filtered out by level: no channel card either.
    expect(searchLibrary(LIB, INDEX, 'productivity', { ...O, levelFilter: 'easy' }).channels).toEqual([]);
    expect(searchLibrary(LIB, INDEX, 'cnbc', O).channels.map((c) => c.id)).toEqual(['ch2']);
    // Found by its name, but none of its videos is at the chosen level.
    expect(searchLibrary(LIB, INDEX, 'cnbc', { ...O, levelFilter: 'fit' }).channels).toEqual([]);
    expect(searchLibrary(LIB, INDEX, 'tech', O).videos.map((h) => h.video.id)).toEqual([C.id]);
    expect(searchLibrary(LIB, INDEX, 'history', O).videos.map((h) => h.video.id)).toEqual([B.id]);
    // A word only in a channel title: no word result.
    expect(searchLibrary(LIB, INDEX, 'abdaal', O).word).toBeNull();
  });

  it('needs every word, else falls back to any word', () => {
    const all = searchLibrary(LIB, INDEX, 'productivity focus', O);
    expect(all.match).toBe('all');
    expect(all.videos.map((h) => h.video.id)).toEqual([A.id]);
    expect(all.videos[0]!.line!.en).toBe('Productivity, focus and resources');
    expect(all.word).toBeNull();
    const any = searchLibrary(LIB, INDEX, 'productivity singapore', O);
    expect(any.match).toBe('any');
    expect(any.videos).toHaveLength(2);
    expect(searchLibrary(LIB, INDEX, 'zebra', O).videos).toEqual([]);
  });

  it('filters by level and length, and sorts by date', () => {
    const q = 'resources productivity phones tech singapore';
    const ids = (o: Partial<SearchOptions>) => searchLibrary(LIB, INDEX, q, { ...O, ...o }).videos.map((h) => h.video.id);
    expect(ids({ sort: 'newest' })).toEqual([C.id, A.id, B.id]);
    expect(ids({ levelFilter: 'easy' })).toEqual([C.id]);
    expect(ids({ levelFilter: 'fit' })).toEqual([A.id]);
    expect(ids({ levelFilter: 'challenge' })).toEqual([B.id]);
    expect(ids({ length: 'short' })).toEqual([B.id]);
    expect(ids({ length: 'medium' })).toEqual([A.id]);
    expect(ids({ length: 'long' })).toEqual([C.id]);
  });

  it('finds a Vietnamese query in the Vietnamese subtitles when English finds nothing', () => {
    const port = searchLibrary(LIB, INDEX, 'Cảng  NHỎ', O);
    expect(port.videos.map((h) => [h.video.id, h.count, h.line?.i])).toEqual([[B.id, 1, 1]]);
    expect(port.clips.map((c) => c.id)).toEqual(['k3']);
    expect(port.word).toBeNull();
    expect(searchLibrary(LIB, INDEX, 'sự thật', O).clips.map((c) => c.id)).toEqual(['k1']);
    const both = (o: Partial<SearchOptions>) => searchLibrary(LIB, INDEX, 'n', { ...O, ...o }).videos.map((h) => h.video.id);
    expect(both({})).toEqual([A.id, B.id]);
    expect(both({ sort: 'newest' })).toEqual([A.id, B.id]);
    expect(both({ levelFilter: 'easy' })).toEqual([]);
    expect(searchLibrary(LIB, INDEX, 'không có', O).videos).toEqual([]);
    const two: Library = { ...LIB, clips: [...clips, clip('k5', B.id, { firstCue: 1, lastCue: 1, start: 0 })] };
    expect(searchLibrary(two, INDEX, 'cảng', O).clips.map((c) => c.id)).toEqual(['k5', 'k3']);
  });

  it('copes with a video missing from the index', () => {
    const lone: Library = { videos: [C], clips: [clip('k9', C.id)], channels: channelsOf([C], []) };
    expect(searchLibrary(lone, INDEX, 'phones', O).clips).toEqual([]);
  });
});

describe('highlight, distance and suggestions', () => {
  it('marks every form of the query words', () => {
    expect(highlight('Resources, a resource!', ['resources'], INDEX.forms)).toEqual([
      { text: 'Resources', hit: true },
      { text: ', a ', hit: false },
      { text: 'resource', hit: true },
      { text: '!', hit: false },
    ]);
    expect(highlight('no match', ['x'], {})).toEqual([{ text: 'no match', hit: false }]);
    expect(highlight('a resource', ['resource'], {})).toEqual([
      { text: 'a ', hit: false },
      { text: 'resource', hit: true },
    ]);
  });

  it('measures edit distance with an early stop', () => {
    expect(distance('productivty', 'productivity')).toBe(1);
    expect(distance('kitten', 'sitting')).toBe(3);
    expect(distance('a', 'abcd')).toBe(3);
    expect(distance('abcdef', 'uvwxyz', 2)).toBe(3);
  });

  it('suggests close words that the library uses', () => {
    expect(didYouMean(LIB, INDEX, 'productivty')).toBe('productivity');
    expect(didYouMean(LIB, INDEX, 'resorces focus')).toBe('resources focus');
    expect(didYouMean(LIB, INDEX, 'productivity')).toBeNull();
    expect(didYouMean(LIB, INDEX, 'qqqqqqqq')).toBeNull();
    // Short words allow one typo only; equal distance prefers the more used word.
    expect(didYouMean(LIB, INDEX, 'fokus')).toBe('focus');
    expect(didYouMean(LIB, INDEX, 'fcus')).toBe('focus');
    expect(didYouMean(LIB, INDEX, 'cot')).toBe('cut');
  });

  it('offers example searches that find something', () => {
    expect(tryTerms(LIB, INDEX)).toEqual(['productivity', 'resources', 'focus', 'history']);
  });
});
