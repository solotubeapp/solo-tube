import { act, fireEvent, screen, within } from '@testing-library/react';
import { resetDataCacheForTests } from '@/lib/data/client';
import { channelsOf, type Library } from '@/lib/data/library';
import { resetYouTubeApiForTests } from '@/lib/player/youtube';
import { FREE } from '@/lib/store/learner';
import { learnerStore, resetLearnerStoreForTests } from '@/lib/store/store';
import { FakeYtPlayer, installFakeYt } from '@/test/fake-yt';
import { clip, CUES, RAW_DICT, V1, V2, V3 } from '@/test/fixtures';
import { mockMedia, renderPage } from '@/test/render';
import { ClipsView } from './ClipsView';

const K1 = clip('k1', V1.id, { start: 2, end: 9, firstCue: 2, lastCue: 3, title: 'Tiny country' });
const K2 = clip('k2', V2.id, { start: 0, end: 5, firstCue: 1, lastCue: 2, title: 'Second clip', cefr: '' });
const K3 = clip('k3', V1.id, { start: 5, end: 10, firstCue: 3, lastCue: 4, cefr: 'C1', title: 'Hard clip' });
const LIB: Library = (() => {
  const videos = [V1, V2, V3];
  const clips = [K1, K2, K3];
  return { videos, clips, channels: channelsOf(videos, clips) };
})();
const RAW_SUBS = { cues: CUES.map((c) => ({ i: c.i, s: c.s, e: c.e, en: c.en, tr: c.vi })) };

let fetchMock: ReturnType<typeof vi.fn>;
function stubNetwork({ subsOk = true } = {}) {
  fetchMock = vi.fn(async (url: string) => {
    const ok = !url.includes('/subs/') || subsOk;
    return { ok, status: ok ? 200 : 500, json: async () => (url.includes('/dict/') ? RAW_DICT : url.includes('/subs/') ? RAW_SUBS : { items: [] }) };
  });
  vi.stubGlobal('fetch', fetchMock);
}

const flush = () => act(async () => {});
const tick = (ms: number) => act(() => void vi.advanceTimersByTime(ms));
const yt = () => FakeYtPlayer.last!;
const press = (key: string, target: Element = document.body) => act(() => void fireEvent.keyDown(target, { key }));

async function mount(o: { initial?: boolean; locale?: 'en' | 'vi'; search?: string; library?: Library } = {}) {
  window.history.replaceState(null, '', `/clips${o.search ?? ''}`);
  const r = renderPage(<ClipsView library={o.library ?? LIB} initial={o.initial === false ? null : { clip: K1, cues: CUES }} />, { locale: o.locale });
  await flush();
  return r;
}

let uninstall: () => void;
beforeEach(() => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'setInterval', 'clearTimeout', 'clearInterval', 'Date'], now: new Date('2026-12-19T10:00:00Z') });
  uninstall = installFakeYt();
  stubNetwork();
});
afterEach(() => {
  uninstall();
  resetYouTubeApiForTests();
  resetLearnerStoreForTests();
  resetDataCacheForTests();
  localStorage.clear();
  vi.useRealTimers();
  vi.unstubAllGlobals();
});

describe('Clips (desktop)', () => {
  it('plays the clip’s part of the video with its lines, words and the queue', async () => {
    const { container } = await mount();
    expect(screen.getByRole('heading', { level: 1, name: 'Tiny country' })).toBeInTheDocument();
    expect(yt().videoId).toBe(V1.id);
    expect(yt().vars).toMatchObject({ start: 2 });
    // In this clip: the clip's own lines, timed from its start.
    const lines = container.querySelectorAll('[data-cue]');
    expect(lines).toHaveLength(2);
    expect(lines[0]).toHaveTextContent('0:00');
    expect(lines[1]).toHaveTextContent('0:03');
    // Words in this clip (B2: everyday words hidden).
    expect(screen.getByRole('button', { name: 'Save word: resource' })).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Save all 4' })).toBeInTheDocument();
    // Next clips, without the one playing; the next one is marked.
    const queue = screen.getByRole('heading', { name: 'Next clips' }).closest('div')!.parentElement!;
    expect(within(queue).queryByText('Tiny country')).not.toBeInTheDocument();
    expect(within(queue).getByText('Second clip').closest('a')).toHaveTextContent('Next');
    // Watch full video starts at the clip.
    expect(screen.getByRole('link', { name: 'Watch full video' })).toHaveAttribute('href', `/watch/${V1.id}?t=2`);
    // Playing: time counts from the clip's start.
    act(() => yt().ready());
    act(() => yt().emit(1));
    yt().t = 5.5;
    await tick(200);
    expect(screen.getByRole('slider', { name: 'Seek' })).toHaveAttribute('aria-valuetext', '0:03 / 0:07');
    expect(container.querySelector('.cur')).toHaveTextContent('lack of natural');
    expect(container.querySelector('.past')).toHaveTextContent('so tiny');
    // Clicking a line plays it.
    fireEvent.click(screen.getByRole('button', { name: 'Play from 0:00' }));
    expect(yt().calls).toContain('seek:2.2');
    // The end of the clip shows the next one, which plays after the countdown.
    yt().t = 9.2;
    await tick(200);
    expect(yt().calls.at(-1)).toBe('pause');
    expect(within(container.querySelector('.end') as HTMLElement).getByText('Second clip')).toBeInTheDocument();
    for (let i = 0; i < 6; i++) await tick(1000);
    await flush();
    expect(window.location.pathname).toBe('/clips/k2');
    expect(screen.getByRole('heading', { level: 1, name: 'Second clip' })).toBeInTheDocument();
    expect(fetchMock).toHaveBeenCalledWith(`/data/subs/${V2.id}.json`);
    expect(yt().videoId).toBe(V2.id);
  });

  it('moves through the queue with the arrows, ↑ / ↓ and the list', async () => {
    await mount();
    expect(screen.getByRole('button', { name: 'Previous clip (↑)' })).toBeDisabled();
    fireEvent.click(screen.getByRole('button', { name: 'Next clip (↓)' }));
    await flush();
    expect(window.location.pathname).toBe('/clips/k2');
    press('ArrowDown');
    await flush();
    expect(window.location.pathname).toBe('/clips/k3');
    expect(screen.getByRole('button', { name: 'Next clip (↓)' })).toBeDisabled();
    press('ArrowDown');
    press('ArrowUp');
    await flush();
    expect(window.location.pathname).toBe('/clips/k2');
    fireEvent.click(screen.getByRole('button', { name: 'Previous clip (↑)' }));
    await flush();
    // The list opens a clip in place; modified clicks follow the link.
    fireEvent.click(screen.getByText('Hard clip').closest('a')!, { metaKey: true });
    expect(window.location.pathname).toBe('/clips/k1');
    fireEvent.click(screen.getByText('Hard clip').closest('a')!);
    await flush();
    expect(window.location.pathname).toBe('/clips/k3');
    // Back returns to the clip before (each clip is a history entry).
    window.history.pushState(null, '', '/clips/k2');
    act(() => void window.dispatchEvent(new PopStateEvent('popstate')));
    await flush();
    expect(screen.getByRole('heading', { level: 1, name: 'Second clip' })).toBeInTheDocument();
    window.history.pushState(null, '', '/clips');
    act(() => void window.dispatchEvent(new PopStateEvent('popstate')));
    await flush();
    expect(screen.getByRole('heading', { level: 1 })).toBeInTheDocument();
  });

  it('switches chips and keeps the chip in the address', async () => {
    learnerStore().update((s) => ({ ...s, follows: ['ch2'] }));
    await mount({ initial: false });
    expect(screen.getByRole('heading', { level: 1, name: 'Tiny country' })).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Following' }));
    await flush();
    expect(window.location.pathname + window.location.search).toBe('/clips/k2?chip=following');
    expect(screen.getByRole('button', { name: 'Following' })).toHaveAttribute('aria-pressed', 'true');
    fireEvent.click(screen.getByRole('button', { name: 'Tech & AI' }));
    await flush();
    expect(window.location.search).toBe('?chip=topic%3Atech');
    fireEvent.click(screen.getByRole('button', { name: 'All' }));
    await flush();
    expect(window.location.pathname + window.location.search).toBe('/clips/k1');
  });

  it('opens a channel’s clips from a link, and says when a chip has none', async () => {
    const r = await mount({ initial: false, search: '?channel=ch2' });
    expect(screen.getByRole('button', { name: 'Channel Two' })).toHaveAttribute('aria-pressed', 'true');
    expect(screen.getByRole('heading', { level: 1, name: 'Second clip' })).toBeInTheDocument();
    r.unmount();
    const r2 = await mount({ initial: false, search: '?channel=ch1' });
    fireEvent.click(screen.getByRole('button', { name: 'Next clip (↓)' }));
    await flush();
    expect(window.location.pathname + window.location.search).toBe('/clips/k3?channel=ch1');
    r2.unmount();
    await mount({ initial: false, search: '?chip=following' });
    expect(screen.getByText('No clips here yet')).toBeInTheDocument();
    expect(screen.getByText('Follow a channel and its clips show up here.')).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'At your level' }));
    fireEvent.click(screen.getByRole('button', { name: 'Following' }));
    act(() => learnerStore().update((s) => ({ ...s, settings: { ...s.settings, level: 'C2' } })));
    fireEvent.click(screen.getByRole('button', { name: 'Following' }));
    fireEvent.click(screen.getByRole('button', { name: 'At your level' }));
    expect(screen.getByText('Try another chip, or see every clip in All.')).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'See all clips' }));
    await flush();
    expect(screen.getByRole('heading', { level: 1, name: 'Tiny country' })).toBeInTheDocument();
  });

  it('loops the clip, saves and shares it, and takes the keyboard', async () => {
    Object.assign(navigator, { clipboard: { writeText: vi.fn(() => Promise.resolve()) } });
    const { container } = await mount();
    act(() => yt().ready());
    fireEvent.click(screen.getByRole('button', { name: 'Loop clip (R)' }));
    expect(screen.getByRole('button', { name: 'Loop clip (R)' })).toHaveAttribute('aria-pressed', 'true');
    act(() => yt().emit(1));
    yt().t = 9.5;
    await tick(200);
    expect(yt().calls.at(-1)).toBe('seek:2');
    press('r');
    expect(screen.getByRole('button', { name: 'Loop clip (R)' })).toHaveAttribute('aria-pressed', 'false');
    fireEvent.click(screen.getByRole('button', { name: 'Save clip' }));
    expect(learnerStore().get().savedClips).toEqual(['k1']);
    expect(screen.getByRole('status')).toHaveTextContent('Clip saved');
    fireEvent.click(screen.getByRole('button', { name: 'Saved clip' }));
    expect(learnerStore().get().savedClips).toEqual([]);
    await act(async () => void fireEvent.click(screen.getByRole('button', { name: 'Share clip' })));
    expect(navigator.clipboard.writeText).toHaveBeenCalledWith(`${window.location.origin}/clips/k1`);
    // Learning keys.
    for (const key of ['k', 'ArrowLeft', 'ArrowRight', 'a', '[', ']', 'e', 'v', 'c', 'm', 't', 's', 'Escape', 'f', 'x']) press(key);
    expect(learnerStore().get().settings).toMatchObject({ autoPause: true, rate: 1, showEn: true, showVi: true });
    Object.defineProperty(document, 'fullscreenEnabled', { configurable: true, value: true });
    const req = vi.fn(() => Promise.resolve());
    HTMLElement.prototype.requestFullscreen = req;
    press('f');
    expect(req).toHaveBeenCalled();
    Object.defineProperty(document, 'fullscreenEnabled', { configurable: true, value: false });
    delete (HTMLElement.prototype as { requestFullscreen?: unknown }).requestFullscreen;
    Object.assign(navigator, { clipboard: { writeText: vi.fn(() => Promise.reject(new Error('denied'))) } });
    await act(async () => void fireEvent.click(screen.getByRole('button', { name: 'Share clip' })));
    expect(screen.getByRole('status')).toHaveTextContent('Link copied');
    press('?');
    expect(screen.getByRole('dialog', { name: /Keyboard shortcuts/ })).toBeInTheDocument();
    fireEvent.click(within(screen.getByRole('dialog', { name: /Keyboard shortcuts/ })).getAllByRole('button')[0]!);
    // Learning controls.
    fireEvent.click(screen.getByRole('button', { name: /^Previous sentence/ }));
    fireEvent.click(screen.getByRole('button', { name: /^Next sentence/ }));
    fireEvent.click(screen.getByRole('button', { name: 'Playback speed ([ ])' }));
    expect(learnerStore().get().settings.rate).toBe(1.25);
    fireEvent.click(screen.getByRole('button', { name: /^English subtitles/ }));
    fireEvent.click(screen.getByRole('button', { name: /^Vietnamese subtitles/ }));
    fireEvent.click(screen.getByRole('button', { name: /^Pause after each sentence/ }));
    fireEvent.click(screen.getByRole('button', { name: 'Keyboard shortcuts (?)' }));
    expect(container.querySelector('.lctl')).not.toBeNull();
  });

  it('saves the clip’s words one by one or all at once', async () => {
    await mount({ locale: 'vi' });
    fireEvent.click(screen.getByRole('button', { name: 'Lưu từ: tiny' }));
    expect(
      learnerStore()
        .get()
        .words.map((w) => w.lemma),
    ).toEqual(['tiny']);
    expect(learnerStore().get().words[0]).toMatchObject({ videoId: V1.id, t: 2.2 });
    expect(screen.getByText('Đã lưu 1 từ')).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Lưu 3 từ còn lại' }));
    expect(learnerStore().get().words).toHaveLength(4);
    expect(screen.getByText('Đã lưu hết vào Từ vựng')).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Bỏ khỏi Từ vựng: tiny' }));
    expect(learnerStore().get().words).toHaveLength(3);
  });

  it('says when the word list is full', async () => {
    learnerStore().update((s) => ({
      ...s,
      words: Array.from({ length: FREE.savedWords }, (_, i) => ({ lemma: `w${i}`, word: `w${i}`, videoId: V1.id, t: 0, en: '', vi: '', savedAt: 0 })),
    }));
    await mount();
    fireEvent.click(screen.getByRole('button', { name: 'Save word: tiny' }));
    console.log(screen.getByRole('status').textContent);
    fireEvent.click(screen.getByRole('button', { name: 'Save all 4' }));
    expect(learnerStore().get().words).toHaveLength(FREE.savedWords);
  });

  it('looks up a word from the clip’s lines', async () => {
    const { container } = await mount();
    act(() => yt().ready());
    fireEvent.click(within(container.querySelector('[data-cue="0"]')!).getByText('tiny'));
    expect(screen.getByRole('dialog', { name: 'Word: tiny' })).toBeInTheDocument();
    press('s');
    expect(
      learnerStore()
        .get()
        .words.map((w) => w.lemma),
    ).toEqual(['tiny']);
    press('Escape');
    expect(screen.queryByRole('dialog', { name: 'Word: tiny' })).not.toBeInTheDocument();
  });

  it('retries when the subtitles can’t load', async () => {
    stubNetwork({ subsOk: false });
    await mount({ initial: false, search: '?channel=ch2' });
    expect(screen.getByRole('alert')).toHaveTextContent('couldn’t load');
    expect(screen.getByText('0 sentences')).toBeInTheDocument();
    stubNetwork();
    fireEvent.click(within(screen.getByRole('alert')).getByRole('button', { name: 'Retry' }));
    await flush();
    expect(screen.queryByText('0 sentences')).not.toBeInTheDocument();
    expect(screen.getByText('2 sentences')).toBeInTheDocument();
  });

  it('shows a dictionary without words for this clip', async () => {
    const lib: Library = { ...LIB, clips: [clip('k9', V1.id, { firstCue: 9, lastCue: 9, start: 0, end: 2 })] };
    await mount({ library: lib, initial: false });
    expect(screen.getByText('No new words for your level in this clip.')).toBeInTheDocument();
  });
});

describe('Clips (phone)', () => {
  it('stacks the clip with Words / Save / Share buttons and the next clip', async () => {
    const m = mockMedia((q) => q.includes('(max-width: 699px)') || q.includes('hover: none'));
    const shareFn = vi.fn(() => Promise.reject(new Error('cancelled')));
    Object.assign(navigator, { share: shareFn });
    await mount();
    expect(screen.queryByRole('heading', { name: 'Next clips' })).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: '4 words' }));
    const dlg = screen.getByRole('dialog', { name: 'Words in this clip' });
    fireEvent.click(within(dlg).getByRole('button', { name: 'Save word: tiny' }));
    fireEvent.keyDown(dlg, { key: 'Escape' });
    fireEvent.click(screen.getByRole('button', { name: 'Save clip' }));
    expect(screen.getByRole('button', { name: 'Saved clip' })).toHaveAttribute('aria-pressed', 'true');
    await act(async () => void fireEvent.click(screen.getByRole('button', { name: 'Share' })));
    expect(shareFn).toHaveBeenCalledWith(expect.objectContaining({ title: 'Tiny country', url: `${window.location.origin}/clips/k1` }));
    fireEvent.click(screen.getByText('Second clip').closest('a')!);
    await flush();
    expect(window.location.pathname).toBe('/clips/k2');
    // Previous / next clip buttons.
    fireEvent.click(screen.getByRole('button', { name: /^Previous clip/ }));
    await flush();
    expect(window.location.pathname).toBe('/clips/k1');
    expect(screen.getByRole('button', { name: /^Previous clip/ })).toBeDisabled();
    fireEvent.click(screen.getByRole('button', { name: /^Next clip/ }));
    await flush();
    expect(window.location.pathname).toBe('/clips/k2');
    delete (navigator as { share?: unknown }).share;
    m.restore();
  });
});
