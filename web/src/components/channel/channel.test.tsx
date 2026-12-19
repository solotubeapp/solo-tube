import { act, fireEvent, screen, within } from '@testing-library/react';
import { resetDataCacheForTests } from '@/lib/data/client';
import { channelsOf, type Library } from '@/lib/data/library';
import { FREE } from '@/lib/store/learner';
import { learnerStore, resetLearnerStoreForTests } from '@/lib/store/store';
import { toDict } from '@/lib/words/dict';
import { toSearchIndex } from '@/lib/search/search';
import { clip, LIB, RAW_DICT, V1, V3, V4, video } from '@/test/fixtures';
import { renderPage } from '@/test/render';
import { channelCefr, channelVideos, firstLine, mergeVocab, sortVideos } from './channel-logic';
import { ChannelView } from './ChannelView';

const INDEX = {
  videos: [{ id: V1.id, cues: [[1, 4, 'Natural resources matter', 'Tài nguyên']] }],
  forms: { resources: 'resource' },
};

let fetchMock: ReturnType<typeof vi.fn>;
function stub(o: { dict?: unknown; indexOk?: boolean } = {}) {
  fetchMock = vi.fn(async (url: string) => {
    const isIndex = url.includes('search.json');
    const ok = isIndex ? (o.indexOk ?? true) : true;
    return { ok, status: ok ? 200 : 500, json: async () => (isIndex ? INDEX : (o.dict ?? RAW_DICT)) };
  });
  vi.stubGlobal('fetch', fetchMock);
  vi.stubGlobal(
    'Audio',
    class {
      play = vi.fn(() => Promise.resolve());
      pause = vi.fn();
    },
  );
}
const flush = () => act(async () => {});
const ch1 = LIB.channels.find((c) => c.id === 'ch1')!;

async function mount(o: { library?: Library; channelId?: string; locale?: 'en' | 'vi' } = {}) {
  const lib = o.library ?? LIB;
  const r = renderPage(<ChannelView channel={lib.channels.find((c) => c.id === (o.channelId ?? 'ch1'))!} library={lib} />, { locale: o.locale });
  await flush();
  await flush();
  return r;
}

beforeEach(() => stub());
afterEach(() => {
  resetDataCacheForTests();
  resetLearnerStoreForTests();
  localStorage.clear();
  vi.unstubAllGlobals();
});

describe('channel logic', () => {
  it('lists, rates and sorts the channel videos', () => {
    const vs = channelVideos(LIB, 'ch1');
    expect(vs.map((v) => v.id)).toEqual([V4.id, V1.id, V3.id]);
    expect(channelCefr(vs)).toBe('C1');
    expect(channelCefr([video('x', { cefr: 'B1' }), video('y', { cefr: 'B1' }), video('z', { cefr: 'C1' })])).toBe('B1');
    expect(channelCefr([video('x', { cefr: '?' })])).toBe('');
    expect(sortVideos(vs, 'oldest', 'B2').map((v) => v.id)).toEqual([V3.id, V1.id, V4.id]);
    expect(sortVideos(vs, 'latest', 'B2').map((v) => v.id)).toEqual([V4.id, V1.id, V3.id]);
    expect(
      sortVideos([video('h', { cefr: 'C2' }), video('e', { cefr: 'A2' }), video('s', { cefr: 'B2+' }), video('f', { cefr: 'B2' })], 'level', 'B2').map(
        (v) => v.id,
      ),
    ).toEqual(['f', 's', 'e', 'h']);
  });

  it('merges the vocabulary of the videos and finds a line for a word', () => {
    const d = toDict(RAW_DICT);
    const m = mergeVocab([
      { videoId: 'a', dict: d },
      { videoId: 'b', dict: d },
    ]);
    expect(m[0]).toMatchObject({ lemma: 'tiny', n: 6, videoId: 'a' });
    expect(firstLine(toSearchIndex(INDEX), V1.id, 'resource')).toEqual({ s: 4, en: 'Natural resources matter', vi: 'Tài nguyên' });
    expect(firstLine(toSearchIndex(INDEX), V1.id, 'zebra')).toBeNull();
    expect(firstLine(null, V1.id, 'resource')).toBeNull();
  });
});

describe('Channel page', () => {
  it('shows the channel, follows it, and saves its new words', async () => {
    await mount();
    expect(screen.getByRole('heading', { level: 1, name: 'Channel One' })).toBeInTheDocument();
    expect(screen.getByText('3 videos · 3 clips on Solo Tube')).toBeInTheDocument();
    expect(screen.getByText(/Business, Science/)).toBeInTheDocument();
    expect(screen.getByRole('link', { name: /Play all clips/ })).toHaveAttribute('href', '/clips?channel=ch1');
    fireEvent.click(screen.getByRole('button', { name: 'Follow' }));
    expect(learnerStore().get().follows).toEqual(['ch1']);
    expect(screen.getByRole('status')).toHaveTextContent('Following Channel One');
    fireEvent.click(screen.getByRole('button', { name: 'Following' }));
    expect(screen.getByRole('status')).toHaveTextContent('Unfollowed Channel One');
    // New words: B2 hides everyday words.
    const learn = screen.getByRole('region', { name: 'Most-used words you don’t know yet' });
    expect(learn).toHaveTextContent('tiny');
    expect(learn).not.toHaveTextContent('country');
    fireEvent.click(within(learn).getByRole('button', { name: 'Save all 4' }));
    expect(
      learnerStore()
        .get()
        .words.map((w) => w.lemma)
        .sort(),
    ).toEqual(['drive', 'natural', 'resource', 'tiny']);
    expect(
      learnerStore()
        .get()
        .words.find((w) => w.lemma === 'resource'),
    ).toMatchObject({ t: 4, en: 'Natural resources matter' });
    expect(
      learnerStore()
        .get()
        .words.find((w) => w.lemma === 'tiny'),
    ).toMatchObject({ t: 0, en: '' });
    expect(screen.getByRole('status')).toHaveTextContent('4 words saved to Words');
    expect(screen.queryByRole('region', { name: 'Most-used words you don’t know yet' })).not.toBeInTheDocument();
  });

  it('says when the word list is full', async () => {
    const words = Array.from({ length: FREE.savedWords - 1 }, (_, i) => ({ lemma: `s${i}`, word: `s${i}`, videoId: V1.id, t: 0, en: '', vi: '', savedAt: 1 }));
    act(() => learnerStore().update((s) => ({ ...s, words })));
    await mount();
    fireEvent.click(screen.getByRole('button', { name: 'Save all 4' }));
    expect(screen.getByRole('status')).toHaveTextContent('1 word saved to Words');
    act(() => learnerStore().update((s) => ({ ...s, words: [...words, { ...words[0]!, lemma: 'zz' }] })));
    fireEvent.click(screen.getByRole('button', { name: 'Save all 4' }));
    expect(screen.getByRole('status')).toHaveTextContent('Your word list is full');
  });

  it('sorts videos and switches between the tabs', async () => {
    stub({ indexOk: false });
    await mount();
    const titles = () => screen.getAllByRole('link', { name: /^Video / }).map((a) => a.getAttribute('aria-label'));
    fireEvent.click(screen.getByRole('button', { name: 'Oldest' }));
    expect(screen.getByRole('button', { name: 'Oldest' })).toHaveAttribute('aria-pressed', 'true');
    fireEvent.click(screen.getByRole('button', { name: 'At your level' }));
    expect(titles().length).toBeGreaterThan(0);
    fireEvent.click(screen.getByRole('tab', { name: 'Clips' }));
    expect(screen.getByRole('tabpanel')).toHaveAttribute('aria-labelledby', 'ch-tab-clips');
    expect(screen.getAllByText(/^Clip k/)).toHaveLength(3);
    // Words: the full list with pronunciation and save toggles.
    fireEvent.click(screen.getByRole('tab', { name: 'Words' }));
    const resource = screen.getByRole('button', { name: 'Save word: resource' });
    fireEvent.click(screen.getByRole('button', { name: 'Play US pronunciation: resource' }));
    expect(screen.getByRole('button', { name: 'Play US pronunciation: resource' })).toHaveClass('audOn');
    fireEvent.click(resource);
    expect(learnerStore().get().words[0]).toMatchObject({ lemma: 'resource', t: 0 });
    expect(screen.getByRole('status')).toHaveTextContent('“resource” saved to Words');
    fireEvent.click(screen.getByRole('button', { name: 'Remove from Words: resource' }));
    expect(screen.getByRole('status')).toHaveTextContent('“resource” removed from Words');
    const words = Array.from({ length: FREE.savedWords }, (_, i) => ({ lemma: `s${i}`, word: `s${i}`, videoId: V1.id, t: 0, en: '', vi: '', savedAt: 1 }));
    act(() => learnerStore().update((s) => ({ ...s, words })));
    fireEvent.click(screen.getByRole('button', { name: 'Save word: resource' }));
    expect(screen.getByRole('status')).toHaveTextContent('Your word list is full');
    // About.
    fireEvent.click(screen.getByRole('tab', { name: 'About' }));
    expect(screen.getByRole('heading', { name: 'About Channel One' })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: /Open the channel on YouTube/ })).toHaveAttribute('href', 'https://www.youtube.com/channel/ch1');
    fireEvent.click(screen.getByRole('tab', { name: 'Videos' }));
  });

  it('shows "See all" past four clips, and the empty states', async () => {
    const many: Library = { ...LIB, clips: [1, 2, 3, 4, 5].map((n) => clip(`m${n}`, V1.id, { start: n })) };
    many.channels = channelsOf(many.videos, many.clips);
    const r = await mount({ library: many });
    expect(screen.getAllByText(/^Clip m/)).toHaveLength(4);
    fireEvent.click(screen.getByRole('button', { name: 'See all 5' }));
    expect(screen.getAllByText(/^Clip m/)).toHaveLength(5);
    r.unmount();
    // No clips, no level, no topics, no new words.
    const odd = video('eeeeeeeeeee', { cefr: '?', topicIds: [], channel: { id: 'chZ', title: 'Zed', thumbnailUrl: '' } });
    const lone: Library = { videos: [odd], clips: [], channels: channelsOf([odd], []) };
    stub({ dict: { entries: {}, forms: {}, vocab: [] } });
    await mount({ library: lone, channelId: 'chZ', locale: 'vi' });
    expect(screen.queryByRole('link', { name: /Phát tất cả clip/ })).not.toBeInTheDocument();
    expect(screen.queryByText('A little challenge')).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole('tab', { name: 'Clip' }));
    expect(screen.getByText('Kênh này chưa có clip.')).toBeInTheDocument();
    fireEvent.click(screen.getByRole('tab', { name: 'Từ vựng' }));
    expect(screen.getByText('Video của kênh này chưa có từ mới hợp trình độ của bạn.')).toBeInTheDocument();
    fireEvent.click(screen.getByRole('tab', { name: 'Giới thiệu' }));
    expect(screen.getAllByText('–')).toHaveLength(2);
  });

  it('shows a skeleton until the words load, and ignores loads after leaving', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn(() => new Promise(() => {})),
    );
    const r = renderPage(<ChannelView channel={ch1} library={LIB} />);
    fireEvent.click(screen.getByRole('tab', { name: 'Words' }));
    expect(document.querySelector('.sk')).not.toBeNull();
    r.unmount();
    resetDataCacheForTests();
    stub();
    renderPage(<ChannelView channel={ch1} library={LIB} />).unmount();
    await flush();
  });
});
