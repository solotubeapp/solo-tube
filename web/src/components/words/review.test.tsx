import { act, fireEvent, screen } from '@testing-library/react';
import { renderToString } from 'react-dom/server';
import { I18nProvider } from '@/i18n';
import { resetDataCacheForTests } from '@/lib/data/client';
import { resetClockForTests } from '@/lib/hooks/use-clock';
import type { SavedWord } from '@/lib/store/learner';
import { learnerStore, resetLearnerStoreForTests } from '@/lib/store/store';
import { freshCard } from '@/lib/words/fsrs';
import { LIB, RAW_DICT, V1 } from '@/test/fixtures';
import { renderPage } from '@/test/render';
import { ReviewView } from './ReviewView';

const NOW = new Date('2026-12-19T10:00:00Z').getTime();
const DAY = 86_400_000;
const w = (lemma: string, o: Partial<SavedWord> = {}): SavedWord => ({
  lemma,
  word: lemma,
  videoId: V1.id,
  t: 65,
  en: `It's so ${lemma}, really`,
  vi: 'nói',
  savedAt: NOW,
  ...o,
});

let audios: string[];
beforeEach(() => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'setInterval', 'clearTimeout', 'clearInterval', 'Date'], now: NOW });
  const dict = { ...RAW_DICT, entries: { ...RAW_DICT.entries, odd: { lemma: 'odd', pos: 'phrase', meaning: 'lạ', definition: '' } } };
  vi.stubGlobal(
    'fetch',
    vi.fn(async () => ({ ok: true, status: 200, json: async () => dict })),
  );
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
});
afterEach(() => {
  resetLearnerStoreForTests();
  resetDataCacheForTests();
  resetClockForTests();
  localStorage.clear();
  vi.useRealTimers();
  vi.unstubAllGlobals();
});

const flush = () => act(async () => {});
const press = (key: string, target: Element = document.body) => act(() => void fireEvent.keyDown(target, { key }));
const seed = (words: SavedWord[]) => learnerStore().update((s) => ({ ...s, words }));

describe('Flashcard review', () => {
  it('renders nothing of the session on the server', () => {
    const html = renderToString(
      <I18nProvider locale="en">
        <ReviewView library={LIB} />
      </I18nProvider>,
    );
    expect(html).not.toContain('Card 1');
  });

  it('says when nothing is due', async () => {
    renderPage(<ReviewView library={LIB} />);
    await flush();
    expect(screen.getByText('Nothing to review')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Back to Words' })).toHaveAttribute('href', '/words');
  });

  it('flips cards, schedules answers and repeats missed words', async () => {
    seed([w('tiny', { savedAt: NOW - 2 }), w('drive', { savedAt: NOW - 1, videoId: '', en: '' }), w('odd', { vi: '' })]);
    const { container } = renderPage(<ReviewView library={LIB} />);
    await flush();
    expect(screen.getByText('Card 1 of 3')).toBeInTheDocument();
    expect(screen.getByText('tiny')).toBeInTheDocument();
    expect(screen.getByText('/tiny/')).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Play tiny' }));
    expect(audios).toEqual(['/data/audio/v1/tiny/us.mp3']);
    // Space on the page flips (and plays the word); keys 1 / 2 only after flipping.
    press('2');
    press('x');
    press(' ', screen.getByRole('button', { name: 'Play tiny' }));
    expect(screen.queryByText('nghĩa tiny; khác')).not.toBeInTheDocument();
    press(' ');
    expect(screen.getByText('nghĩa tiny; khác')).toBeInTheDocument();
    expect(screen.getByText('adjective')).toBeInTheDocument();
    expect(container.querySelector('mark')).toHaveTextContent('tiny,');
    expect(screen.getByRole('link', { name: /Watch this moment/ })).toHaveAttribute('href', `/watch/${V1.id}?t=65`);
    press('k', document.body);
    act(() => void fireEvent.keyDown(document.body, { key: '1', ctrlKey: true }));
    press('1');
    // Missed: back of the queue, scheduled 10 minutes out.
    expect(
      learnerStore()
        .get()
        .words.find((x) => x.lemma === 'tiny')!.card,
    ).toMatchObject({ state: 1, due: NOW + 600_000 });
    expect(screen.getByText('drive')).toBeInTheDocument();
    expect(screen.getByText('Card 2 of 4')).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Show meaning' }));
    // No sentence saved: no "You heard it here".
    expect(screen.queryByText('You heard it here')).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: /Got it/ }));
    expect(
      learnerStore()
        .get()
        .words.find((x) => x.lemma === 'drive')!.card!.state,
    ).toBe(2);
    expect(screen.getByText('Card 3 of 4')).toBeInTheDocument();
    // An entry without a definition, a sentence without a translation, an unknown part of speech.
    press('Enter');
    expect(screen.getByText('phrase')).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: /Study again/ }));
    press(' ');
    press('2');
    press(' ');
    press('2');
    expect(screen.getByText('Done for now')).toBeInTheDocument();
    expect(screen.getByText('3 words reviewed, 2 studied again.')).toBeInTheDocument();
    expect(screen.getByText(/^Next review (tomorrow|Dec)/)).toBeInTheDocument();
    press(' ');
  });

  it('skips a word removed meanwhile, and shows a word missing from the dictionary', async () => {
    seed([w('zzz', { savedAt: NOW - 2 }), w('gone', { savedAt: NOW - 1 })]);
    renderPage(<ReviewView library={LIB} />);
    await flush();
    act(() => learnerStore().update((s) => ({ ...s, words: s.words.filter((x) => x.lemma !== 'zzz') })));
    expect(screen.getByText('gone')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Play gone' })).not.toBeInTheDocument();
    press(' ');
    expect(screen.getByText('You heard it here')).toBeInTheDocument();
    press('2');
    expect(screen.getByText('1 word reviewed.')).toBeInTheDocument();
    expect(screen.getByText(/^Next review Dec 21/)).toBeInTheDocument();
  });

  it('works when the dictionary can’t load', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn(async () => ({ ok: false, status: 500, json: async () => ({}) })),
    );
    seed([w('tiny', { card: { ...freshCard(0), due: NOW - DAY } })]);
    renderPage(<ReviewView library={LIB} />);
    await flush();
    press(' ');
    expect(screen.getByText('You heard it here')).toBeInTheDocument();
  });
});
