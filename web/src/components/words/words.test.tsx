import { act, fireEvent, screen, within } from '@testing-library/react';
import { resetDataCacheForTests } from '@/lib/data/client';
import { resetClockForTests } from '@/lib/hooks/use-clock';
import { FREE, type SavedWord } from '@/lib/store/learner';
import { learnerStore, resetLearnerStoreForTests } from '@/lib/store/store';
import { freshCard } from '@/lib/words/fsrs';
import { LIB, RAW_DICT, V1 } from '@/test/fixtures';
import { mockMedia, renderPage } from '@/test/render';
import { WordsView } from './WordsView';

const NOW = new Date('2026-12-19T10:00:00Z').getTime();
const DAY = 86_400_000;
const card = (due: number, stability: number) => ({ ...freshCard(0), state: 2 as const, step: null, stability, difficulty: 5, due, lastReview: NOW - DAY });
const w = (lemma: string, o: Partial<SavedWord> = {}): SavedWord => ({
  lemma,
  word: lemma,
  videoId: V1.id,
  t: 65,
  en: `say ${lemma}`,
  vi: 'nói',
  savedAt: NOW,
  ...o,
});

let fetchMock: ReturnType<typeof vi.fn>;
let audios: string[];
function stub(ok = true) {
  const dict = { ...RAW_DICT, entries: { ...RAW_DICT.entries, uk: { lemma: 'uk', pos: 'phrase', meaning: 'chỉ UK', audio_uk: 'data/audio/v1/uk/uk.mp3' } } };
  fetchMock = vi.fn(async () => ({ ok, status: ok ? 200 : 500, json: async () => dict }));
  vi.stubGlobal('fetch', fetchMock);
  audios = [];
  vi.stubGlobal(
    'Audio',
    class {
      play = vi.fn(() => Promise.resolve());
      pause = vi.fn();
      constructor(src: string) {
        audios.push(src);
      }
    },
  );
}

const flush = () => act(async () => {});
const seed = (words: SavedWord[], minutes: Record<string, number> = {}) => learnerStore().update((s) => ({ ...s, words, minutes }));

async function mount(locale: 'en' | 'vi' = 'en') {
  const r = renderPage(<WordsView library={LIB} />, { locale });
  await flush();
  return r;
}

beforeEach(() => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'setInterval', 'clearTimeout', 'clearInterval', 'Date'], now: NOW });
  stub();
});
afterEach(() => {
  resetLearnerStoreForTests();
  resetDataCacheForTests();
  resetClockForTests();
  localStorage.clear();
  vi.useRealTimers();
  vi.unstubAllGlobals();
});

describe('Words (desktop)', () => {
  it('shows the empty state with a way to add a word', async () => {
    await mount();
    expect(screen.getByText('No saved words yet')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: /Find a video/ })).toHaveAttribute('href', '/');
    fireEvent.click(screen.getByRole('button', { name: 'Add a word' }));
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' });
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Add a word' }));
    const dlg = screen.getByRole('dialog', { name: 'Add a word' });
    fireEvent.change(within(dlg).getByRole('textbox'), { target: { value: 'Resources' } });
    fireEvent.click(within(dlg).getByRole('button', { name: 'Save word: resource' }));
    expect(learnerStore().get().words[0]).toMatchObject({ lemma: 'resource', videoId: '' });
    expect(screen.getByRole('status')).toHaveTextContent('resource');
    // The page now lists it; the dialog stays open for another word.
    expect(screen.getByText('1 saved word from 0 videos')).toBeInTheDocument();
    fireEvent.change(within(dlg).getByRole('textbox'), { target: { value: 'resource' } });
    expect(within(dlg).getByText('Saved')).toBeInTheDocument();
    fireEvent.change(within(dlg).getByRole('textbox'), { target: { value: 'zzz' } });
    expect(within(dlg).getByText('Not in the Solo Tube dictionary yet.')).toBeInTheDocument();
    fireEvent.click(within(dlg).getByRole('button', { name: 'Close (Esc)' }));
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
  });

  it('lists saved words with pronunciation, meaning, source and memory', async () => {
    seed(
      [
        w('tiny'),
        w('resource', { card: card(NOW - DAY, 2), savedAt: NOW - 1 }),
        w('drive', { card: card(NOW + DAY, 3), savedAt: NOW - 2 }),
        w('natural', { card: card(NOW + 9 * DAY, 30), savedAt: NOW - 3, videoId: '' }),
        w('unknown', { savedAt: NOW - 4 }),
        w('uk', { savedAt: NOW - 5 }),
      ],
      { '2026-12-19': 120, '2026-12-18': 90 },
    );
    const { container } = await mount();
    expect(screen.getByText('6 saved words from 1 video')).toBeInTheDocument();
    expect(screen.getByText('4 words due today')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: /Start review/ })).toHaveAttribute('href', '/words/review');
    expect(screen.getByRole('link', { name: /Dictation/ })).toHaveAttribute('href', '/words/dictation');
    expect(screen.getByText('6 of 50 free saved words')).toBeInTheDocument();
    expect(screen.getByText('44 left')).toBeInTheDocument();
    // Stats: learning, mastered, streak (two days).
    const kpis = [...container.querySelectorAll('.kn')].map((e) => e.textContent);
    expect(kpis).toEqual(['1', '1', '2']);
    const rows = container.querySelectorAll('tbody tr');
    expect(rows).toHaveLength(6);
    expect(rows[5]).toHaveTextContent('phrase');
    fireEvent.click(within(rows[5] as HTMLElement).getByRole('button', { name: 'Play uk' }));
    expect(rows[0]).toHaveTextContent('tinyNewadjective');
    expect(rows[0]).toHaveTextContent('nghĩa tiny; khác');
    expect(within(rows[0] as HTMLElement).getByRole('link')).toHaveAttribute('href', `/watch/${V1.id}?t=65`);
    expect(rows[1]).toHaveTextContent('Due');
    expect(rows[3]).toHaveTextContent('Added by you');
    expect(within(rows[3] as HTMLElement).getByRole('img', { name: 'Memory 4 of 5' })).toBeInTheDocument();
    // No dictionary entry: no pronunciation to play.
    expect(within(rows[4] as HTMLElement).getByRole('button', { name: 'Play unknown' })).toBeDisabled();
    fireEvent.click(within(rows[0] as HTMLElement).getByRole('button', { name: 'Play tiny' }));
    expect(audios).toEqual(['/data/audio/v1/uk/uk.mp3', '/data/audio/v1/tiny/us.mp3']);
    // Filters, search, sort.
    fireEvent.click(screen.getByRole('button', { name: 'Mastered 1' }));
    expect(container.querySelectorAll('tbody tr')).toHaveLength(1);
    fireEvent.click(screen.getByRole('button', { name: 'All 6' }));
    fireEvent.change(screen.getByRole('searchbox', { name: 'Search your words' }), { target: { value: 'drive' } });
    expect(container.querySelectorAll('tbody tr')).toHaveLength(1);
    fireEvent.change(screen.getByRole('searchbox', { name: 'Search your words' }), { target: { value: 'nothing' } });
    expect(screen.getByText('No saved words match.')).toBeInTheDocument();
    fireEvent.change(screen.getByRole('searchbox', { name: 'Search your words' }), { target: { value: '' } });
    fireEvent.click(screen.getByRole('button', { name: 'Recently saved' }));
    fireEvent.click(screen.getByRole('menuitemradio', { name: 'A to Z' }));
    expect(container.querySelector('tbody tr')).toHaveTextContent('drive');
  });

  it('removes a word from its menu, with undo', async () => {
    seed([w('tiny'), w('drive', { videoId: '' })]);
    await mount();
    fireEvent.click(screen.getByRole('button', { name: 'More for tiny' }));
    const menu = screen.getByRole('menu');
    expect(within(menu).getByRole('menuitem', { name: 'Watch this sentence' })).toHaveAttribute('href', `/watch/${V1.id}?t=65`);
    // Escape and a click outside close it; a click inside doesn't.
    fireEvent.keyDown(menu, { key: 'Escape' });
    expect(screen.queryByRole('menu')).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'More for tiny' }));
    fireEvent.keyDown(screen.getByRole('menu'), { key: 'a' });
    fireEvent.pointerDown(screen.getByRole('menu'));
    expect(screen.getByRole('menu')).toBeInTheDocument();
    fireEvent.pointerDown(document.body);
    expect(screen.queryByRole('menu')).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'More for drive' }));
    expect(within(screen.getByRole('menu')).queryByRole('menuitem', { name: 'Watch this sentence' })).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'More for drive' }));
    fireEvent.click(screen.getByRole('button', { name: 'More for tiny' }));
    fireEvent.click(screen.getByRole('menuitem', { name: 'Remove' }));
    expect(
      learnerStore()
        .get()
        .words.map((x) => x.lemma),
    ).toEqual(['drive']);
    fireEvent.click(within(screen.getByRole('status')).getByRole('button', { name: 'Undo' }));
    expect(
      learnerStore()
        .get()
        .words.map((x) => x.lemma),
    ).toEqual(['tiny', 'drive']);
  });

  it('says when nothing is due, and when the dictionary can’t load', async () => {
    stub(false);
    seed([w('drive', { card: card(NOW + DAY, 3) })]);
    await mount('vi');
    expect(screen.getByText('Đã ôn xong')).toBeInTheDocument();
    expect(screen.getByText(/Lần ôn tới ngày mai lúc/)).toBeInTheDocument();
    expect(screen.queryByRole('link', { name: /Bắt đầu ôn/ })).not.toBeInTheDocument();
    expect(screen.getByRole('alert')).toHaveTextContent('Không tải được từ điển');
    // The page's retry (still offline).
    fireEvent.click(within(screen.getByRole('alert')).getByRole('button', { name: 'Thử lại' }));
    await flush();
    expect(screen.getByRole('alert')).toBeInTheDocument();
    // Add a word says so too, and retries.
    fireEvent.click(screen.getByRole('button', { name: 'Thêm từ' }));
    const dlg = screen.getByRole('dialog', { name: 'Thêm từ' });
    expect(within(dlg).getByRole('alert')).toBeInTheDocument();
    stub();
    fireEvent.click(within(dlg).getByRole('button', { name: 'Thử lại' }));
    fireEvent.change(within(dlg).getByRole('textbox'), { target: { value: 'ti' } });
    expect(dlg.querySelector('.sk')).not.toBeNull();
    await flush();
    expect(within(dlg).getByRole('button', { name: 'Lưu từ: tiny' })).toBeInTheDocument();
    fireEvent.keyDown(dlg, { key: 'Escape' });
    expect(screen.queryByRole('alert')).not.toBeInTheDocument();
  });

  it('shows later reviews by date, and nothing scheduled', async () => {
    seed([w('drive', { card: card(NOW + 5 * DAY, 3) })]);
    const r = await mount();
    expect(screen.getByText(/^Next review [A-Z][a-z]{2} \d+$/)).toBeInTheDocument();
    r.unmount();
    seed([w('drive', { card: { ...card(NOW + 5 * DAY, 3), due: NOW + 60_000 } })]);
    const r2 = await mount();
    expect(screen.getByText(/^Next review today at/)).toBeInTheDocument();
    r2.unmount();
    seed([w('drive', { card: card(NOW + DAY, 3) })]);
    const r3 = await mount();
    expect(screen.getByText(/^Next review tomorrow at/)).toBeInTheDocument();
    r3.unmount();
    // A full free list, and no words due nor scheduled is impossible; full list shows 0 left.
    seed(Array.from({ length: FREE.savedWords }, (_, i) => w(`w${i}`)));
    await mount();
    expect(screen.getByText('0 left')).toBeInTheDocument();
  });

  it('says when the free list is full while adding', async () => {
    seed(Array.from({ length: FREE.savedWords }, (_, i) => w(`w${i}`)));
    await mount();
    fireEvent.click(screen.getByRole('button', { name: 'Add a word' }));
    fireEvent.change(screen.getByRole('textbox', { name: 'Type an English word' }), { target: { value: 'tiny' } });
    fireEvent.click(screen.getByRole('button', { name: 'Save word: tiny' }));
    expect(learnerStore().get().words).toHaveLength(FREE.savedWords);
  });
});

describe('Words (phone)', () => {
  it('lists words in rows, with an icon to add', async () => {
    const m = mockMedia((q) => q.includes('(max-width: 699px)'));
    seed([w('tiny'), w('drive', { videoId: '' })]);
    const { container } = await mount();
    expect(screen.getByText('2 words due')).toBeInTheDocument();
    expect(container.querySelector('table')).toBeNull();
    expect(container.querySelectorAll('.mrow')).toHaveLength(2);
    expect(container.querySelector('.mrow')).toHaveTextContent(`${V1.title.split(' | ')[0]} · 1:05`);
    expect(screen.getByText('Added by you')).toBeInTheDocument();
    // A row opens the moment the word was saved from.
    expect(container.querySelector('.mrow a')).toHaveAttribute('href', `/watch/${V1.id}?t=65`);
    fireEvent.click(screen.getByRole('button', { name: 'Add a word' }));
    expect(screen.getByRole('dialog')).toBeInTheDocument();
    m.restore();
  });

  it('says Tap, not Click, on touch screens', async () => {
    const m = mockMedia((q) => q.includes('hover: none'));
    seed([w('tiny')]);
    const first = await mount();
    expect(screen.getByText('Tap to flip')).toBeInTheDocument();
    first.unmount();
    seed([]);
    await mount();
    expect(screen.getByText(/tap any word in the captions/)).toBeInTheDocument();
    m.restore();
  });
});
