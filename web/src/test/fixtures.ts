import type { Clip } from '@/lib/catalog/clips';
import type { Cue, VideoCard, VideoDetail } from '@/lib/catalog/types';
import { channelsOf, type Library } from '@/lib/data/library';
import { toDict } from '@/lib/words/dict';

export const video = (id: string, o: Partial<VideoDetail> = {}): VideoDetail => ({
  id,
  title: `Video ${id}`,
  thumbnailUrl: '',
  durationSec: 300,
  publishedAt: '2020-05-01T00:00:00Z',
  level: 6,
  cefr: 'B2',
  topicIds: [1],
  channel: { id: 'ch1', title: 'Channel One', thumbnailUrl: '' },
  description: 'A description. More at https://example.com/more',
  ...o,
});

export const V1 = video('aaaaaaaaaaa', { title: 'Why is Singapore so rich? | CNBC Explains', cefr: 'B2+', level: 7, topicIds: [1, 5] });
export const V2 = video('bbbbbbbbbbb', { cefr: 'B2', topicIds: [2], channel: { id: 'ch2', title: 'Channel Two', thumbnailUrl: 'https://x/y.jpg' } });
export const V3 = video('ccccccccccc', { cefr: 'A2', topicIds: [1] });
export const V4 = video('ddddddddddd', { cefr: 'C1', topicIds: [3], publishedAt: '2024-01-01T00:00:00Z', durationSec: 900 });

export const clip = (id: string, videoId: string, o: Partial<Clip> = {}): Clip => ({
  id,
  videoId,
  start: 10,
  end: 40,
  firstCue: 1,
  lastCue: 3,
  title: `Clip ${id}`,
  cefr: 'B2',
  ...o,
});

export const LIB: Library = (() => {
  const videos: VideoCard[] = [V1, V2, V3, V4];
  const clips = [clip('k1', V1.id), clip('k2', V1.id), clip('k3', V1.id), clip('k4', V2.id)];
  return { videos, clips, channels: channelsOf(videos, clips) };
})();

export const CUES: Cue[] = [
  { i: 1, s: 0, e: 2, en: 'Singapore is a tiny country,', vi: 'Singapore là một đất nước nhỏ bé,' },
  { i: 2, s: 2.2, e: 4, en: "so tiny you can't drive far", vi: 'nhỏ đến mức' },
  { i: 3, s: 5, e: 7, en: 'and lack of natural resources — really.', vi: '' },
  { i: 4, s: 8, e: 10, en: 'Resources matter for tiny places', vi: 'Tài nguyên' },
];

const entry = (lemma: string, o: Record<string, string> = {}) => ({
  lemma,
  pos: 'noun',
  ipa_us: `/${lemma}/`,
  ipa_uk: `/${lemma}-uk/`,
  meaning: `nghĩa ${lemma}; khác`,
  definition: `định nghĩa ${lemma}`,
  tip: `mẹo ${lemma}`,
  audio_us: `data/audio/v1/${lemma}/us.mp3`,
  audio_uk: `data/audio/v1/${lemma}/uk.mp3`,
  audio_us_slow: `data/audio/v1/${lemma}/us-slow.mp3`,
  ...o,
});

export const RAW_DICT = {
  entries: {
    tiny: entry('tiny', { pos: 'adjective' }),
    resource: entry('resource'),
    country: entry('country'),
    drive: entry('drive', { pos: 'verb', tip: '' }),
    natural: entry('natural', { audio_uk: '', audio_us_slow: '' }),
  },
  forms: { resources: 'resource' },
  vocab: [
    { lemma: 'resource', tier: 3, n: 2 },
    { lemma: 'country', tier: 2, n: 1 },
    { lemma: 'tiny', tier: 3, n: 3 },
    { lemma: 'natural', tier: 3, n: 1 },
    { lemma: 'drive', tier: 3, n: 1 },
  ],
};

export const DICT = toDict(RAW_DICT);
