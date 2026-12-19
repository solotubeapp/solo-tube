import { act, fireEvent, screen, within } from '@testing-library/react';
import { resetDataCacheForTests } from '@/lib/data/client';
import { FREE } from '@/lib/store/learner';
import { learnerStore, resetLearnerStoreForTests } from '@/lib/store/store';
import { LIB, RAW_DICT, V1, V2 } from '@/test/fixtures';
import { renderPage, router } from '@/test/render';
import { SearchView } from './SearchView';

const INDEX = {
  videos: [
    {
      id: V1.id,
      cues: [
        [1, 0, 'Singapore is a tiny country,', 'Singapore là một đất nước nhỏ bé,'],
        [2, 2.2, 'with no natural resources', ''],
        [3, 5, 'Resources matter', 'Tài nguyên'],
      ],
    },
    { id: V2.id, cues: [[1, 0, 'A tiny drive', 'x']] },
  ],
  forms: { resources: 'resource' },
};
const EXPLAIN = { items: [{ i: 2, answer: { meaning: 'Không có tài nguyên.', points: [], tip: 'Mẹo.' } }] };

let fetchMock: ReturnType<typeof vi.fn>;
function stub(o: { index?: unknown; ok?: (url: string) => boolean; explain?: unknown } = {}) {
  fetchMock = vi.fn(async (url: string) => {
    const ok = o.ok ? o.ok(url) : true;
    const body = url.includes('search.json') ? (o.index ?? INDEX) : url.includes('/explain/') ? (o.explain ?? EXPLAIN) : RAW_DICT;
    return { ok, status: ok ? 200 : 500, json: async () => body };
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

const setQuery = (q: string) => ((globalThis as { __search?: string }).__search = q ? `q=${encodeURIComponent(q)}` : '');
const flush = () => act(async () => {});

async function mount(q: string, locale: 'en' | 'vi' = 'en') {
  setQuery(q);
  const r = renderPage(<SearchView library={LIB} />, { locale });
  await flush();
  await flush();
  return r;
}

beforeEach(() => stub());
afterEach(() => {
  setQuery('');
  resetDataCacheForTests();
  resetLearnerStoreForTests();
  localStorage.clear();
  vi.unstubAllGlobals();
});

describe('Search page', () => {
  it('asks for a query, with examples that find something', async () => {
    await mount('');
    expect(screen.getByRole('heading', { level: 1, name: 'Search Solo Tube' })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'resources' })).toHaveAttribute('href', '/search?q=resources');
    expect(screen.queryByRole('toolbar', { name: 'Search filters' })).not.toBeInTheDocument();
    expect(document.title).toBe('Search · Solo Tube');
  });

  it('shows the word, its videos with the matching line, and clips', async () => {
    await mount('resources');
    expect(document.title).toBe('resources – Search · Solo Tube');
    const word = screen.getByRole('region', { name: 'Word: resource' });
    expect(word).toHaveTextContent('nghĩa resource; khác');
    expect(word).toHaveTextContent('mẹo resource');
    expect(word).toHaveTextContent('Heard in 1 video and 3 clips on Solo Tube');
    // Pronunciation.
    fireEvent.click(within(word).getByRole('button', { name: 'Play US pronunciation' }));
    fireEvent.click(within(word).getByRole('button', { name: 'Play slowly' }));
    // The video with its best line, linked at that time.
    const line = screen.getByRole('link', { name: 'Play from 0:02' });
    expect(line).toHaveAttribute('href', `/watch/${V1.id}?t=2`);
    expect(line.querySelector('mark')).toHaveTextContent('resources');
    expect(screen.getByText('“resources” is said 2 times in this video')).toBeInTheDocument();
    expect(screen.getByRole('heading', { level: 3 })).toHaveTextContent(V1.title);
    expect(screen.getByText(/· 2020 · Business, /)).toBeInTheDocument();
    // Clips that say it.
    expect(screen.getByRole('region', { name: 'Clips that say “resources”' })).toBeInTheDocument();
    // Save the word from that line.
    fireEvent.click(within(word).getByRole('button', { name: 'Save word' }));
    expect(learnerStore().get().words[0]).toMatchObject({ lemma: 'resource', videoId: V1.id, t: 2.2, en: 'with no natural resources' });
    expect(screen.getByRole('status')).toHaveTextContent('“resource” saved to Words');
    fireEvent.click(within(word).getByRole('button', { name: 'Saved' }));
    expect(screen.getByRole('status')).toHaveTextContent('“resource” removed from Words');
  });

  it('explains the matching line with AI, once', async () => {
    await mount('resources');
    const word = screen.getByRole('region', { name: 'Word: resource' });
    fireEvent.click(within(word).getByRole('button', { name: 'AI explain' }));
    expect(word.querySelector('.sk')).not.toBeNull();
    await flush();
    expect(word).toHaveTextContent('Không có tài nguyên.');
    expect(word).toHaveTextContent('Mẹo.');
    expect(word).toHaveTextContent(`${FREE.aiExplains - 1} of ${FREE.aiExplains} AI explain tries left · one-time, not daily`);
    expect(within(word).getByRole('button', { name: 'AI explain' })).toBeDisabled();
  });

  it('says when an explanation is missing, or failed, or the free ones are used', async () => {
    stub({ explain: { items: [] } });
    const first = await mount('resources');
    fireEvent.click(screen.getByRole('button', { name: 'AI explain' }));
    await flush();
    expect(screen.getByText('AI explain isn’t ready for this sentence yet.')).toBeInTheDocument();
    first.unmount();
    resetDataCacheForTests();
    stub({ ok: (url) => !url.includes('/explain/') });
    const second = await mount('resources');
    fireEvent.click(screen.getByRole('button', { name: 'AI explain' }));
    await flush();
    expect(screen.getByText('AI explain isn’t ready for this sentence yet.')).toBeInTheDocument();
    second.unmount();
    act(() => learnerStore().update((s) => ({ ...s, aiUsed: FREE.aiExplains })));
    await mount('resources');
    fireEvent.click(screen.getByRole('button', { name: 'AI explain' }));
    expect(screen.getByText(/You’ve used your AI explain tries/)).toBeInTheDocument();
  });

  it('says when the word list is full, and when a word is not in the dictionary', async () => {
    const words = Array.from({ length: FREE.savedWords }, (_, i) => ({ lemma: `s${i}`, word: `s${i}`, videoId: V2.id, t: 0, en: '', vi: '', savedAt: 1 }));
    act(() => learnerStore().update((s) => ({ ...s, words })));
    await mount('singapore');
    const word = screen.getByRole('region', { name: 'Word: singapore' });
    expect(word).toHaveTextContent('Not in the Solo Tube dictionary yet');
    fireEvent.click(within(word).getByRole('button', { name: 'Save word' }));
    expect(screen.getByRole('status')).toHaveTextContent('Your word list is full');
  });

  it('lists channels to follow and filters by kind', async () => {
    await mount('channel');
    const follow = screen.getAllByRole('button', { name: 'Follow' })[0]!;
    fireEvent.click(follow);
    expect(learnerStore().get().follows).toEqual(['ch1']);
    expect(screen.getAllByRole('button', { name: 'Following' })[0]).toHaveAttribute('aria-pressed', 'true');
    fireEvent.click(screen.getAllByRole('button', { name: 'Following' })[0]!);
    expect(learnerStore().get().follows).toEqual([]);
    expect(screen.getAllByText(/usually B2/).length).toBeGreaterThan(0);
    const bar = screen.getByRole('toolbar', { name: 'Search filters' });
    fireEvent.click(within(bar).getByRole('button', { name: 'Videos' }));
    expect(screen.queryByRole('button', { name: 'Follow' })).not.toBeInTheDocument();
    fireEvent.click(within(bar).getByRole('button', { name: 'Words' }));
    expect(screen.getByText('Nothing matches these filters.')).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Clear filters' }));
    expect(within(bar).getByRole('button', { name: 'All' })).toHaveAttribute('aria-pressed', 'true');
    fireEvent.click(within(bar).getByRole('button', { name: 'Channels' }));
    expect(screen.getAllByRole('button', { name: 'Follow' }).length).toBeGreaterThan(0);
  });

  it('shows every clip on the Clips tab, and offers "See all" past four', async () => {
    stub({
      index: {
        videos: [
          {
            id: V1.id,
            cues: [
              [1, 10, 'tiny', ''],
              [2, 20, 'tiny', ''],
              [3, 30, 'tiny', ''],
            ],
          },
        ],
        forms: {},
      },
    });
    const many = {
      ...LIB,
      clips: [1, 2, 3, 4, 5].map((n) => ({ id: `m${n}`, videoId: V1.id, start: n, end: n + 20, firstCue: 1, lastCue: 3, title: `Clip m${n}`, cefr: 'B2' })),
    };
    setQuery('tiny');
    renderPage(<SearchView library={many} />);
    await flush();
    await flush();
    expect(screen.getAllByText(/^Clip m/)).toHaveLength(4);
    fireEvent.click(screen.getByRole('button', { name: 'See all 5' }));
    expect(screen.getAllByText(/^Clip m/)).toHaveLength(5);
    expect(screen.getByRole('button', { name: 'Clips' })).toHaveAttribute('aria-pressed', 'true');
  });

  it('filters by level and length with menus, and sorts by date', async () => {
    await mount('tiny');
    const bar = screen.getByRole('toolbar', { name: 'Search filters' });
    fireEvent.click(within(bar).getByRole('button', { name: /Level: any/ }));
    fireEvent.click(screen.getByRole('menuitemradio', { name: 'A challenge' }));
    expect(within(bar).getByRole('button', { name: /A challenge/ })).toHaveAttribute('aria-pressed', 'true');
    expect(new URLSearchParams(window.location.search).get('level')).toBe('challenge');
    expect(screen.getAllByRole('heading', { level: 3 }).map((h) => h.textContent)).toEqual([V1.title]);
    fireEvent.click(within(bar).getByRole('button', { name: /Length/ }));
    fireEvent.click(screen.getByRole('menuitemradio', { name: '10–20 min' }));
    expect(screen.queryAllByRole('heading', { level: 3 })).toHaveLength(0);
    fireEvent.click(within(bar).getByRole('button', { name: /10–20 min/ }));
    fireEvent.click(screen.getByRole('menuitemradio', { name: 'Any length' }));
    fireEvent.click(within(bar).getByRole('button', { name: /A challenge/ }));
    fireEvent.click(screen.getByRole('menuitemradio', { name: 'Any level' }));
    fireEvent.click(within(bar).getByRole('button', { name: 'Sort: Relevance' }));
    expect(within(bar).getByRole('button', { name: 'Sort: Newest' })).toHaveAttribute('aria-pressed', 'true');
    expect(new URLSearchParams(window.location.search).get('sort')).toBe('newest');
    fireEvent.click(within(bar).getByRole('button', { name: 'Sort: Newest' }));
    // Back to the defaults: nothing left in the address.
    const left = new URLSearchParams(window.location.search);
    expect([left.get('level'), left.get('len'), left.get('sort')]).toEqual([null, null, null]);
  });

  it('reads the filters from the address, and ignores ones it does not know', async () => {
    setQuery('tiny');
    (globalThis as { __search?: string }).__search += '&type=videos&level=challenge&len=bogus&sort=newest';
    renderPage(<SearchView library={LIB} />);
    await flush();
    await flush();
    const bar = screen.getByRole('toolbar', { name: 'Search filters' });
    expect(within(bar).getByRole('button', { name: /A challenge/ })).toHaveAttribute('aria-pressed', 'true');
    expect(within(bar).getByRole('button', { name: /Length/ })).toHaveAttribute('aria-pressed', 'false');
    expect(within(bar).getByRole('button', { name: 'Sort: Newest' })).toHaveAttribute('aria-pressed', 'true');
    expect(screen.getAllByRole('heading', { level: 3 }).map((h) => h.textContent)).toEqual([V1.title]);
  });

  it('notes a partial match', async () => {
    await mount('singapore drive');
    expect(screen.getByText('No video has all your words, so these have some of them.')).toBeInTheDocument();
    expect(screen.getAllByText('Your words are said 1 time in this video')).toHaveLength(2);
  });

  it('suggests a spelling and videos at your level when nothing is found', async () => {
    await mount('resourcs');
    expect(screen.getByRole('heading', { level: 1, name: 'No results for “resourcs”' })).toBeInTheDocument();
    expect(within(document.querySelector('.state .d') as HTMLElement).getByRole('link', { name: 'resources' })).toHaveAttribute('href', '/search?q=resources');
    expect(screen.getByRole('link', { name: 'Browse videos at your level' })).toHaveAttribute('href', '/');
    expect(screen.getByRole('heading', { name: 'Videos at your level' })).toBeInTheDocument();
  });

  it('has no suggestion when nothing is close', async () => {
    stub({ index: { videos: [], forms: {} } });
    await mount('qqqqqqq', 'vi');
    expect(screen.getByRole('heading', { level: 1, name: 'Không có kết quả cho “qqqqqqq”' })).toBeInTheDocument();
    expect(screen.queryByText('Có phải bạn muốn tìm')).not.toBeInTheDocument();
  });

  it('shows a skeleton while loading, and a retry when the index fails', async () => {
    let fail = true;
    stub({ ok: (url) => !(url.includes('search.json') && fail) });
    setQuery('tiny');
    renderPage(<SearchView library={LIB} />);
    expect(screen.getByLabelText('Searching')).toHaveAttribute('aria-busy', 'true');
    await flush();
    expect(screen.getByRole('alert')).toHaveTextContent('Search couldn’t load');
    fail = false;
    fireEvent.click(screen.getByRole('button', { name: 'Retry' }));
    await flush();
    await flush();
    expect(screen.queryByRole('alert')).not.toBeInTheDocument();
    expect(screen.getAllByRole('heading', { level: 3 }).length).toBeGreaterThan(0);
  });

  it('ignores a load that finishes after leaving the page', async () => {
    setQuery('tiny');
    renderPage(<SearchView library={LIB} />).unmount();
    await flush();
    stub({ ok: () => false });
    resetDataCacheForTests();
    renderPage(<SearchView library={LIB} />).unmount();
    await flush();
    expect(router().push).not.toHaveBeenCalled();
  });
});
