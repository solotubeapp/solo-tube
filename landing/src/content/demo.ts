// Real content shown in the landing page's product shots, copied from the Solo Tube
// library (deploy/web-preview/data): video cRDgnLa42PQ, cue 11 of 171, and dictionary
// entries. Thumbnails load straight from i.ytimg.com (never proxied or re-hosted).

export const ytThumb = (id: string, size: 'mq' | 'hq' | 'maxres' = 'hq') => `https://i.ytimg.com/vi/${id}/${size}default.jpg`;

export const WATCH = {
  videoId: 'cRDgnLa42PQ',
  title: 'Why is Singapore so rich? | CNBC Explains',
  channel: 'CNBC International',
  time: '0:26',
  duration: '6:38',
  progress: 0.065,
  cue: { n: 11, total: 171, before: 'Singapore doesn’t have ', word: 'resources', after: '', vi: 'Singapore không hề có tài nguyên' },
  entry: {
    word: 'resources',
    lemma: 'resource',
    level: 'B1',
    ipaUs: '/ˈrisɔrs/',
    ipaUk: '/rɪˈzɔːs/',
    meaning: 'tài nguyên',
    definition: 'Nguồn của cải hoặc nguyên liệu.',
    tip: 'Mỹ hay nhấn âm 1: RE-source; Anh nhấn âm 2: re-SOURCE /rɪˈzɔːs/.',
  },
} as const;

export const SUBTITLE_DEMO = {
  videoId: 'cRDgnLa42PQ',
  before: 'But it does have something countries ',
  word: 'can’t buy',
  after: '.',
  vi: 'Nhưng họ có thứ mà tiền không mua được.',
} as const;

export const WORD_DEMO = {
  word: 'location',
  ipaUs: '/loʊˈkeɪʃən/',
  ipaUk: '/ləʊˈkeɪʃn/',
  meaning: 'vị trí; địa điểm',
  tip: 'Nhấn âm 2: lo-CA-tion; “-tion” là /ʃən/.',
  audio: { us: '/demo/location-us.mp3', uk: '/demo/location-uk.mp3', slow: '/demo/location-us-slow.mp3' },
} as const;

/** The Clips phone screen (download card on phones): clip 2 of "The Bayesian Trap", paused at 0:08. */
export const CLIP_SCREEN = {
  videoId: 'R13BD8qKeTg',
  title: 'Everything seems impossible until it happens',
  channel: 'Veritasium',
  source: 'The Bayesian Trap',
  time: '0:08',
  duration: '0:37',
  progress: 0.22,
  cue: { before: 'It will seem completely ', word: 'impossible', after: '.', vi: 'Nó sẽ có vẻ hoàn toàn bất khả thi.' },
  next: { videoId: 'XBk9KywTIgk', title: 'History’s first cities were built from mud' },
} as const;

export const CLIP_DEMO = { videoId: 'R13BD8qKeTg', title: 'Everything seems impossible until it happens', meta: 'Veritasium · B2+', duration: '0:37' } as const;

export const AI_DEMO = { question: 'Singapore is a tiny country,' } as const;

export const FLASHCARDS = [
  { word: 'whereabouts', vi: 'nơi chốn; tung tích', status: 'due', from: 'Why is Singapore so rich? · 0:50' },
  { word: 'probability', vi: 'xác suất', status: '3 / 5', from: 'The Bayesian Trap · 1:12' },
  { word: 'nourish', vi: 'nuôi dưỡng', status: '4 / 5', from: 'History’s first empire · 0:13' },
] as const;

export const FIT_DEMO = [
  { videoId: 'XBk9KywTIgk', cefr: 'B1+', fit: 'easy' },
  { videoId: 'FbSNfj2S6Pw', cefr: 'B2', fit: 'fit' },
  { videoId: 'R13BD8qKeTg', cefr: 'B2+', fit: 'stretch' },
] as const;

export const FIT_LABELS = {
  en: { easy: 'Easy for you', fit: 'At your level', stretch: 'A little challenge' },
  vi: { easy: 'Dễ với bạn', fit: 'Vừa sức bạn', stretch: 'Hơi thử thách' },
} as const;

export const CLICK_DEMO = { before: 'connecting Asia to ', word: 'Europe', after: '.', vi: 'kết nối châu Á với châu Âu.' } as const;

export const FLASH_DEMO = { word: 'colony', ipa: '/ˈkɑləni/' } as const;
