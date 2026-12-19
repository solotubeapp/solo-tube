import { act, fireEvent, screen, within } from '@testing-library/react';
import { renderToString } from 'react-dom/server';
import { I18nProvider } from '@/i18n';
import { resetDataCacheForTests } from '@/lib/data/client';
import { channelsOf, type Library } from '@/lib/data/library';
import { checkDictation, dictationHint } from '@/lib/dictation/checker';
import { resetClockForTests } from '@/lib/hooks/use-clock';
import { resetYouTubeApiForTests } from '@/lib/player/youtube';
import { dayOf, FREE, type SavedWord } from '@/lib/store/learner';
import { learnerStore, resetLearnerStoreForTests } from '@/lib/store/store';
import { FakeYtPlayer, installFakeYt } from '@/test/fake-yt';
import { RAW_DICT, V1, V2, V3 } from '@/test/fixtures';
import { renderPage, router } from '@/test/render';
import { isGood, missedWord, shortMeaning, showCounter, sourcesFor } from './dictation-logic';
import { DictationView } from './DictationView';

const NOW = new Date('2026-12-19T10:00:00Z').getTime();
const LIB: Library = { videos: [V1, V2, V3], clips: [], channels: channelsOf([V1, V2, V3], []) };
const SUBS: Record<string, { i: number; s: number; e: number; en: string; tr: string }[]> = {
  [V1.id]: [
    { i: 0, s: 0, e: 2, en: 'Trains here always leave', tr: 'Tàu ở đây luôn chạy' },
    { i: 1, s: 2, e: 4, en: 'right on time, to the second.', tr: 'đúng giờ.' },
    { i: 2, s: 5, e: 8, en: 'The weather is beautiful today.', tr: '' },
  ],
  [V2.id]: [{ i: 0, s: 1, e: 4, en: 'Singapore lacks natural resources entirely.', tr: 'Singapore thiếu tài nguyên.' }],
  [V3.id]: [],
};
const SENTENCES = ['Trains here always leave right on time, to the second.', 'The weather is beautiful today.', 'Singapore lacks natural resources entirely.'];
const DICT = {
  ...RAW_DICT,
  entries: {
    ...RAW_DICT.entries,
    lack: { lemma: 'lack', pos: '', meaning: 'thiếu; không có', definition: '' },
    second: { lemma: 'second', pos: 'odd', meaning: 'giây', definition: '' },
    weather: { lemma: 'weather', pos: 'odd', meaning: 'thời tiết', definition: '' },
  },
  forms: { ...RAW_DICT.forms, lacks: 'lack', resources: 'resource' },
};

let failVideos = new Set<string>();
function stubNetwork() {
  vi.stubGlobal(
    'fetch',
    vi.fn(async (url: string) => {
      const id = /subs\/(\w+)\.json/.exec(url)?.[1];
      const ok = !(id && failVideos.has(id));
      return { ok, status: ok ? 200 : 500, json: async () => (id ? { cues: SUBS[id] } : DICT) };
    }),
  );
}

const flush = () => act(async () => {});
const yt = () => FakeYtPlayer.last!;
const box = () => screen.getByRole('textbox', { name: 'Your answer' });
const type = (text: string) => fireEvent.change(box(), { target: { value: text } });
const enter = (o: { shiftKey?: boolean } = {}) => act(() => void fireEvent.keyDown(box(), { key: 'Enter', ...o }));

/** The sentence on screen, read from its hint. */
function current(): string {
  const shown = screen.queryByRole('button', { name: 'Hide hint' });
  if (!shown) fireEvent.click(screen.getByRole('button', { name: 'Show hint' }));
  const hint = screen.getByLabelText('Hint: first letters').textContent;
  fireEvent.click(screen.getByRole('button', { name: 'Hide hint' }));
  return SENTENCES.find((s) => dictationHint(s) === hint)!;
}

async function mount(o: { locale?: 'en' | 'vi'; library?: Library } = {}) {
  const r = renderPage(<DictationView library={o.library ?? LIB} />, { locale: o.locale });
  await flush();
  await flush();
  return r;
}

function seed(o: { used?: number; words?: SavedWord[]; recent?: string[] } = {}) {
  learnerStore().update((s) => ({
    ...s,
    words: o.words ?? s.words,
    dictation: { day: dayOf(NOW), keys: Array.from({ length: o.used ?? 0 }, (_, i) => `x:${i}`), recent: o.recent ?? [] },
  }));
}

let uninstall: () => void;
beforeEach(() => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'setInterval', 'clearTimeout', 'clearInterval', 'Date'], now: NOW });
  uninstall = installFakeYt();
  failVideos = new Set([V3.id]);
  stubNetwork();
});
afterEach(() => {
  uninstall();
  resetYouTubeApiForTests();
  resetLearnerStoreForTests();
  resetDataCacheForTests();
  resetClockForTests();
  localStorage.clear();
  vi.useRealTimers();
  vi.unstubAllGlobals();
});

describe('Dictation', () => {
  it('renders an empty page on the server', () => {
    const html = renderToString(
      <I18nProvider locale="en">
        <DictationView library={LIB} />
      </I18nProvider>,
    );
    expect(html).not.toContain('Your answer');
  });

  it('plays the sentence from the hidden player, checks the answer and moves on', async () => {
    const { container } = await mount();
    expect(screen.getByRole('heading', { level: 1, name: 'Dictation' })).toBeInTheDocument();
    const play = screen.getByRole('button', { name: 'Play sentence' });
    expect(play).toBeDisabled();
    expect(screen.getByText('Getting the sound ready…')).toBeInTheDocument();
    act(() => yt().ready());
    expect(play).toBeEnabled();
    const sentence = current();
    expect(screen.getByText(/^From “/)).toBeInTheDocument();
    // Play, slow, replay, stop.
    fireEvent.click(play);
    expect(yt().calls).toContain('play');
    expect(screen.getByRole('button', { name: 'Stop' })).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Slow speed' }));
    expect(yt().calls.at(-1)).toBe('rate:0.75');
    expect(screen.getByRole('button', { name: 'Slow speed' })).toHaveAttribute('aria-pressed', 'true');
    fireEvent.click(screen.getByRole('button', { name: 'Replay the sentence' }));
    act(() => yt().emit(1));
    expect(yt().calls.at(-1)).toBe('rate:0.75');
    fireEvent.click(screen.getByRole('button', { name: 'Stop' }));
    expect(yt().calls.at(-1)).toBe('pause');
    // Check is off until something is typed; Shift+Enter is a new line.
    expect(screen.getByRole('button', { name: 'Check' })).toBeDisabled();
    // Pressing Check doesn't take focus from the answer (no layout jump on phones mid-tap).
    expect(fireEvent.mouseDown(screen.getByRole('button', { name: 'Check' }))).toBe(false);
    enter();
    type('trains');
    enter({ shiftKey: true });
    expect(box()).toBeInTheDocument();
    // Enter checks: the two-line result, the score and the translation.
    type(sentence === SENTENCES[0] ? 'trains here always leave right on time to the secant' : 'nothing like it');
    enter();
    expect(screen.queryByRole('textbox')).not.toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Next sentence' })).toHaveFocus();
    expect(container.querySelector('[data-testid=wrote]')).toBeInTheDocument();
    expect(container.querySelector('[data-testid=sentence]')).toHaveTextContent(sentence);
    const r = checkDictation(sentence, sentence === SENTENCES[0] ? 'trains here always leave right on time to the secant' : 'nothing like it');
    expect(screen.getByText(`${r.right} of ${r.total} words right.`)).toBeInTheDocument();
    expect(learnerStore().get().dictation.keys).toHaveLength(1);
    expect(screen.queryByRole('button', { name: 'Show hint' })).not.toBeInTheDocument();
    // Next: a new sentence plays at once (the click is the gesture).
    const calls = yt().calls.length;
    fireEvent.click(screen.getByRole('button', { name: 'Next sentence' }));
    expect(box()).toHaveValue('');
    expect(yt().calls.slice(calls)).toContain('play');
    expect(current()).not.toBe(sentence);
  });

  it('a perfect answer keeps what was typed next to the sentence; slips get a key; missed words get a card to save', async () => {
    const { container } = await mount();
    act(() => yt().ready());
    // Walk to each sentence and answer it.
    for (let n = 0; n < 3; n++) {
      const s = current();
      if (s === SENTENCES[0]) {
        type(`  ${s.toLowerCase()} `);
        enter();
        expect(container.querySelector('[data-testid=wrote]')!.textContent).toBe(s.toLowerCase());
        expect(screen.getByText('Perfect, every word right.')).toBeInTheDocument();
      } else if (s === SENTENCES[1]) {
        type('The wheather is');
        enter();
        expect(screen.getByText('Wavy')).toBeInTheDocument();
        expect(screen.getByText('Green')).toBeInTheDocument();
        expect(screen.getByText(/Listen again and compare/)).toBeInTheDocument();
      } else {
        type('Singapore natural resources entirely');
        enter();
        // "lacks" was missed: what it means here, and a card to save it.
        expect(screen.getByText(/“lacks” here means/)).toBeInTheDocument();
        expect(screen.getByText('thiếu; không có')).toBeInTheDocument();
        fireEvent.click(screen.getByRole('button', { name: 'Save word' }));
        expect(learnerStore().get().words[0]).toMatchObject({ lemma: 'lack', word: 'lacks', videoId: V2.id, en: s, vi: 'Singapore thiếu tài nguyên.' });
        fireEvent.click(screen.getByRole('button', { name: 'Saved' }));
        expect(learnerStore().get().words).toHaveLength(0);
      }
      fireEvent.click(screen.getByRole('button', { name: 'Next sentence' }));
    }
    // Every sentence done.
    expect(screen.getByRole('heading', { name: 'That’s every sentence for now' })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Done' })).toHaveAttribute('href', '/words');
  });

  it('a full word list says so instead of saving', async () => {
    seed({ words: Array.from({ length: FREE.savedWords }, (_, i) => ({ lemma: `w${i}`, word: `w${i}`, videoId: '', t: 0, en: '', vi: '', savedAt: 0 })) });
    await mount();
    act(() => yt().ready());
    while (current() !== SENTENCES[2]) {
      type('x');
      enter();
      fireEvent.click(screen.getByRole('button', { name: 'Next sentence' }));
    }
    type('Singapore lacks natural entirely');
    enter();
    expect(screen.getByText(/“resources” here means/)).toBeInTheDocument();
    expect(screen.getByText('noun')).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Save word' }));
    expect(screen.getByText('Your free word list is full')).toBeInTheDocument();
  });

  it('counts the free sentences and stops at the daily limit', async () => {
    seed({ used: FREE.dictationPerDay - 1 });
    await mount();
    act(() => yt().ready());
    expect(screen.getByRole('button', { name: '1 free sentence left today' })).toBeInTheDocument();
    type('anything');
    enter();
    expect(screen.getByRole('button', { name: 'No free sentences left today' })).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Next sentence' }));
    const dialog = screen.getByRole('dialog');
    expect(within(dialog).getByText('That’s 5 dictation sentences today. Nice work!')).toBeInTheDocument();
    expect(within(dialog).getByText('5/5')).toBeInTheDocument();
    expect(within(dialog).getByRole('link', { name: /Unlimited dictation with Premium/ })).toHaveAttribute('href', expect.stringContaining('#pricing'));
    expect(within(dialog).getByRole('link', { name: /Review your words instead.*Save words from videos/ })).toHaveAttribute('href', '/words');
    // Dismissed with a checked sentence on screen: stay to read it.
    fireEvent.keyDown(dialog, { key: 'Escape' });
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
    expect(router().push).not.toHaveBeenCalled();
    // The counter opens it too; "Come back tomorrow" leaves.
    fireEvent.click(screen.getByRole('button', { name: 'No free sentences left today' }));
    fireEvent.click(screen.getByRole('button', { name: /Come back tomorrow/ }));
    expect(router().push).toHaveBeenCalledWith('/words');
  });

  it('opens on the limit when today’s sentences are used; dismissing leaves', async () => {
    const due: SavedWord = { lemma: 'tiny', word: 'tiny', videoId: V1.id, t: 0, en: '', vi: '', savedAt: 0 };
    seed({ used: FREE.dictationPerDay, words: [due] });
    await mount();
    const dialog = screen.getByRole('dialog');
    expect(within(dialog).getByRole('link', { name: /1 word ready to review/ })).toHaveAttribute('href', '/words/review');
    fireEvent.keyDown(dialog, { key: 'Escape' });
    expect(router().push).toHaveBeenCalledWith('/words');
  });

  it('the review option counts saved words when none is due', async () => {
    const later: SavedWord = {
      lemma: 'tiny',
      word: 'tiny',
      videoId: V1.id,
      t: 0,
      en: '',
      vi: '',
      savedAt: 0,
      card: { state: 2, step: null, stability: 5, difficulty: 5, due: NOW + 86_400_000, lastReview: NOW, reps: 1, lapses: 0 },
    };
    seed({ used: FREE.dictationPerDay, words: [later, { ...later, lemma: 'big' }] });
    await mount({ locale: 'vi' });
    expect(within(screen.getByRole('dialog')).getByRole('link', { name: /2 từ đã lưu/ })).toHaveAttribute('href', '/vi/words');
  });

  it('asks before leaving with an unchecked answer', async () => {
    await mount();
    fireEvent.click(screen.getByRole('button', { name: 'End dictation' }));
    expect(router().push).toHaveBeenCalledWith('/words');
    router().push!.mockClear();
    type('half typed');
    fireEvent.click(screen.getByRole('button', { name: 'End dictation' }));
    const dialog = screen.getByRole('dialog', { name: 'Leave dictation?' });
    fireEvent.click(within(dialog).getByRole('button', { name: 'Keep going' }));
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'End dictation' }));
    fireEvent.keyDown(screen.getByRole('dialog'), { key: 'Escape' });
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'End dictation' }));
    fireEvent.click(within(screen.getByRole('dialog')).getByRole('button', { name: 'Leave' }));
    expect(router().push).toHaveBeenCalledWith('/words');
  });

  it('says when the video or the player can’t play', async () => {
    await mount();
    act(() => yt().ready());
    act(() => yt().error(150));
    expect(screen.getByRole('alert')).toHaveTextContent('This video can’t be played here');
    expect(screen.getByRole('button', { name: 'Play sentence' })).toBeDisabled();
  });

  it('says when YouTube’s player script can’t load', async () => {
    uninstall();
    const append = vi.spyOn(document.head, 'appendChild').mockImplementation((n) => {
      queueMicrotask(() => (n as HTMLScriptElement).onerror?.(new Event('error')));
      return n;
    });
    await mount();
    await flush();
    expect(screen.getByRole('alert')).toHaveTextContent('The YouTube player couldn’t load');
    append.mockRestore();
  });

  it('no sentences yet: points to videos', async () => {
    failVideos = new Set();
    await mount({ library: { videos: [V3], clips: [], channels: [] } });
    expect(screen.getByRole('heading', { name: 'No sentences yet' })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Find a video' })).toHaveAttribute('href', '/');
    expect(screen.getByRole('link', { name: 'End dictation' })).toHaveAttribute('href', '/words');
  });

  it('subtitles that can’t load: try again', async () => {
    failVideos = new Set([V1.id, V2.id, V3.id]);
    await mount();
    expect(screen.getByRole('heading', { name: 'Couldn’t load sentences' })).toBeInTheDocument();
    failVideos = new Set();
    resetDataCacheForTests();
    fireEvent.click(screen.getByRole('button', { name: 'Retry' }));
    expect(screen.getByRole('status', { name: 'Loading' })).toBeInTheDocument();
    await flush();
    await flush();
    expect(box()).toBeInTheDocument();
  });

  it('saved words’ sentences come first; recent ones last', async () => {
    const word = (t: number): SavedWord => ({ lemma: `weather${t}`, word: 'weather', videoId: V1.id, t, en: '', vi: '', savedAt: 0 });
    seed({ words: [word(5), word(30)], recent: [`${V2.id}:0`] });
    await mount({ locale: 'vi' });
    act(() => yt().ready());
    expect(screen.getByRole('heading', { level: 1, name: 'Nghe chép' })).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Xem gợi ý' }));
    expect(screen.getByLabelText('Gợi ý: chữ cái đầu')).toHaveTextContent(dictationHint(SENTENCES[1]!));
  });

  it('unmounting before the player is ready destroys it', async () => {
    const { unmount } = await mount();
    const p = yt();
    unmount();
    act(() => p.ready());
    expect(p.destroyed).toBe(true);
  });
});

describe('dictation edge cases', () => {
  it('without the dictionary, no missed-word card', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn(async (url: string) => {
        const id = /subs\/(\w+)\.json/.exec(url)?.[1];
        return id ? { ok: true, status: 200, json: async () => ({ cues: SUBS[id] }) } : { ok: false, status: 500, json: async () => ({}) };
      }),
    );
    await mount();
    act(() => yt().ready());
    type('zzz');
    enter();
    expect(screen.queryByRole('button', { name: 'Save word' })).not.toBeInTheDocument();
  });

  it('leaving before YouTube’s script arrives makes no player', async () => {
    uninstall();
    const append = vi.spyOn(document.head, 'appendChild').mockImplementation((n) => n);
    const { unmount } = await mount();
    unmount();
    installFakeYt();
    await act(async () => window.onYouTubeIframeAPIReady?.());
    expect(FakeYtPlayer.last).toBeNull();
    append.mockRestore();
  });
});

describe('dictation logic', () => {
  it('missed word: the first meaningful one with a meaning', () => {
    const dict = {
      entries: {
        lack: {
          lemma: 'lack',
          pos: 'verb',
          ipaUs: '',
          ipaUk: '',
          meaning: 'thiếu',
          definition: '',
          tip: '',
          audio: { us: '', uk: '', usSlow: '', ukSlow: '' },
        },
        singapore: {
          lemma: 'singapore',
          pos: 'noun',
          ipaUs: '',
          ipaUk: '',
          meaning: 'Singapore',
          definition: '',
          tip: '',
          audio: { us: '', uk: '', usSlow: '', ukSlow: '' },
        },
        bayes: {
          lemma: 'bayes',
          pos: 'noun',
          ipaUs: '',
          ipaUk: '',
          meaning: 'Bayes (tên riêng)',
          definition: '',
          tip: '',
          audio: { us: '', uk: '', usSlow: '', ukSlow: '' },
        },
      },
      forms: {},
      vocab: [],
    };
    // Names are skipped for the next word the sentence missed.
    expect(missedWord(dict, checkDictation('Singapore and Bayes lack food.', ''))).toMatchObject({ word: 'lack' });
    expect(missedWord(dict, checkDictation("The 5 cats don't lack food.", ''))).toMatchObject({ word: 'lack' });
    expect(missedWord(dict, checkDictation('Food.', ''))).toBeNull();
    expect(missedWord(null, checkDictation('Lack.', ''))).toBeNull();
    expect(shortMeaning('gốc; nguồn, khác')).toBe('gốc');
  });
  it('counter, good score and sources', () => {
    expect([showCounter(1, 5), showCounter(2, 5), showCounter(0, 0)]).toEqual([true, false, false]);
    expect(isGood(checkDictation('a b c d e', 'a b c d'))).toBe(true);
    expect(
      sourcesFor(
        {
          words: [{ videoId: 'gone' } as SavedWord, { videoId: V2.id } as SavedWord],
          progress: { [V3.id]: { t: 1, dur: 2, at: 1 }, [V1.id]: { t: 1, dur: 2, at: 2 } },
        },
        LIB,
      ),
    ).toEqual([V2.id, V1.id, V3.id]);
  });
});
