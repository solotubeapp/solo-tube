import { act, cleanup, fireEvent, screen, within } from '@testing-library/react';
import { resetYouTubeApiForTests } from '@/lib/player/youtube';
import { FREE } from '@/lib/store/learner';
import { learnerStore, resetLearnerStoreForTests } from '@/lib/store/store';
import { FakeYtPlayer, installFakeYt } from '@/test/fake-yt';
import type { VideoDetail } from '@/lib/catalog/types';
import { channelsOf, type Library } from '@/lib/data/library';
import { CUES, LIB, RAW_DICT, V1, V2, video } from '@/test/fixtures';
import { mockMedia, renderPage, router } from '@/test/render';
import { toggleFullscreen } from './Player';
import { untilMidnight } from './watch-logic';
import { toExplains } from '@/lib/words/explain';
import { WatchView } from './WatchView';
import { usePlayer } from './use-player';
import { useState } from 'react';

const EXPLAIN = {
  items: [
    {
      i: 2,
      answer: {
        meaning: 'Nghĩa của câu.',
        points: [
          { term: 'drive far', explain: 'lái xa' },
          { term: 'so tiny', explain: 'rất nhỏ', example: { en: 'So tiny!', tr: 'Nhỏ quá!' } },
          { term: '', explain: 'x' },
        ],
        tip: 'Mẹo câu.',
      },
    },
    { i: 3, answer: { meaning: 'Câu 3.', points: 'bad' } },
    { i: 'x' },
    null,
  ],
};

let fetchMock: ReturnType<typeof vi.fn>;
let audios: { src: string; play: ReturnType<typeof vi.fn>; pause: ReturnType<typeof vi.fn>; onended?: () => void; onerror?: () => void }[];

function stubNetwork({ dict = RAW_DICT as unknown, explain = EXPLAIN as unknown, ok = true } = {}) {
  fetchMock = vi.fn(async (url: string) => ({
    ok,
    status: ok ? 200 : 404,
    json: async () => (url.includes('/dict/') ? dict : explain),
  }));
  vi.stubGlobal('fetch', fetchMock);
  audios = [];
  vi.stubGlobal(
    'Audio',
    class {
      src: string;
      play = vi.fn(() => Promise.resolve());
      pause = vi.fn();
      onended?: () => void;
      onerror?: () => void;
      constructor(src: string) {
        this.src = src;
        audios.push(this as never);
      }
    },
  );
}

const flush = () => act(async () => {});
const tick = (ms: number) => act(() => void vi.advanceTimersByTime(ms));
const yt = () => FakeYtPlayer.last!;
const press = (key: string, target: Element = document.body) => act(() => void fireEvent.keyDown(target, { key }));

async function mount(o: { cues?: typeof CUES; locale?: 'en' | 'vi'; video?: VideoDetail; library?: Library } = {}) {
  const r = renderPage(<WatchView video={o.video ?? V1} cues={o.cues ?? CUES} library={o.library ?? LIB} />, { locale: o.locale });
  await flush();
  return r;
}

async function startPlaying(at = 2.5) {
  act(() => yt().ready());
  act(() => yt().emit(1));
  yt().t = at;
  await tick(200);
}

let uninstall: () => void;
beforeEach(() => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'setInterval', 'clearTimeout', 'clearInterval', 'Date'], now: new Date('2026-12-19T10:00:00Z') });
  uninstall = installFakeYt();
  stubNetwork();
});
afterEach(() => {
  // Unmount first: leaving the page saves its progress, which must not land in the next test's store.
  cleanup();
  uninstall();
  resetYouTubeApiForTests();
  resetLearnerStoreForTests();
  localStorage.clear();
  vi.useRealTimers();
  vi.unstubAllGlobals();
});

describe('Watch page (desktop)', () => {
  it('plays the video with captions over it and the learning controls', async () => {
    const { container } = await mount();
    expect(screen.getByRole('heading', { level: 1, name: V1.title })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'https://example.com/more' })).toHaveAttribute('target', '_blank');
    expect(yt().vars).toMatchObject({ controls: 0, playsinline: 1 });
    expect(yt().vars).not.toHaveProperty('start');
    // Spinner until YouTube is ready, then the big Play button.
    expect(screen.getByRole('img', { name: 'Loading' })).toBeInTheDocument();
    act(() => yt().ready());
    fireEvent.click(screen.getAllByRole('button', { name: 'Play (k)' })[0]!);
    expect(yt().calls).toContain('play');
    act(() => yt().emit(1));
    yt().t = 2.5;
    await tick(200);
    const caps = container.querySelector('.caps')!;
    expect(caps).toHaveTextContent('so tiny you can’t drive far');
    expect(caps).toHaveTextContent('nhỏ đến mức');
    expect(screen.getByText('Sentence 2 / 4')).toBeInTheDocument();
    expect(screen.getByRole('slider', { name: 'Seek' })).toHaveAttribute('aria-valuetext', '0:02 / 5:00');
    // Dictionary chips for the level (B2: everyday words hidden).
    expect(fetchMock).toHaveBeenCalledWith(`/data/dict/${V1.id}.json`);
    expect(screen.getByRole('button', { name: 'Save word: resource' })).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Save word: country' })).not.toBeInTheDocument();
    // Controls fade while playing, come back on mouse move.
    await tick(3000);
    expect(container.querySelector('.idle')).not.toBeNull();
    fireEvent.pointerMove(container.querySelector('.player')!, { pointerType: 'mouse' });
    expect(container.querySelector('.idle')).toBeNull();
    await tick(3000);
    expect(container.querySelector('.idle')).not.toBeNull();
    fireEvent.pointerMove(container.querySelector('.player')!, { pointerType: 'mouse' });
    fireEvent.pointerMove(container.querySelector('.player')!, { pointerType: 'touch' });
    fireEvent.mouseLeave(container.querySelector('.player')!);
    expect(container.querySelector('.idle')).not.toBeNull();
    // Clicking the video pauses it.
    fireEvent.pointerUp(container.querySelector('.tap')!, { pointerType: 'mouse' });
    expect(yt().calls.at(-1)).toBe('pause');
  });

  it('looks up a caption word from the keyboard (Tab, then Enter or Space)', async () => {
    const { container } = await mount();
    await startPlaying();
    const tiny = within(container.querySelector('.caps')!).getByText('tiny');
    expect(tiny).toHaveAttribute('tabindex', '0');
    fireEvent.keyDown(tiny, { key: 'a' });
    expect(screen.queryByRole('dialog', { name: 'Word: tiny' })).not.toBeInTheDocument();
    fireEvent.keyDown(tiny, { key: 'Enter' });
    expect(screen.getByRole('dialog', { name: 'Word: tiny' })).toBeInTheDocument();
    fireEvent.keyDown(within(container.querySelector('.caps')!).getByText('tiny'), { key: ' ' });
    expect(screen.getByRole('dialog', { name: 'Word: tiny' })).toBeInTheDocument();
  });

  it('looks up a word: pauses, shows the card, saves, explains, and resumes on close', async () => {
    const { container } = await mount();
    await startPlaying();
    fireEvent.click(within(container.querySelector('.caps')!).getByText('tiny'));
    expect(yt().calls.at(-1)).toBe('pause');
    act(() => yt().emit(2));
    const card = screen.getByRole('dialog', { name: 'Word: tiny' });
    expect(card).toHaveTextContent('adjective');
    expect(card).toHaveTextContent('nghĩa tiny; khác');
    expect(card).toHaveTextContent(`${FREE.lookupsPerDay - 1} of ${FREE.lookupsPerDay} free lookups left today`);
    expect(screen.getByText(/close to keep watching/)).toBeInTheDocument();
    // Pronunciation.
    fireEvent.click(within(card).getByRole('button', { name: 'Play US pronunciation' }));
    expect(audios[0]!.src).toBe('/data/audio/v1/tiny/us.mp3');
    expect(within(card).getByRole('button', { name: 'Play US pronunciation' })).toHaveClass('audOn');
    act(() => audios[0]!.onended!());
    fireEvent.click(within(card).getByRole('button', { name: 'Play UK pronunciation' }));
    act(() => audios[1]!.onerror!());
    fireEvent.click(within(card).getByRole('button', { name: 'Play slowly' }));
    expect(audios[1]!.pause).toHaveBeenCalled();
    // Tip opens.
    fireEvent.click(within(card).getByRole('button', { name: /Pronunciation tip/ }));
    expect(card).toHaveTextContent('mẹo tiny');
    // Save, then unsave with S.
    fireEvent.click(within(card).getByRole('button', { name: 'Save word' }));
    expect(learnerStore().get().words[0]).toMatchObject({ lemma: 'tiny', videoId: V1.id, t: 2.2 });
    expect(screen.getByRole('status')).toHaveTextContent('“tiny” saved to Words');
    expect(within(card).getByRole('button', { name: 'Saved' })).toHaveAttribute('aria-pressed', 'true');
    expect(within(container.querySelector('.caps')!).getByText('tiny')).toHaveClass('w-saved');
    await press('s');
    expect(learnerStore().get().words).toHaveLength(0);
    expect(screen.getByRole('status')).toHaveTextContent('“tiny” removed from Words');
    // AI explain.
    fireEvent.click(within(card).getByRole('button', { name: 'AI explain' }));
    expect(within(card).getAllByText('', { selector: '.sk' })).toHaveLength(1);
    await flush();
    expect(card).toHaveTextContent('Nghĩa của câu.');
    expect(card).toHaveTextContent('So tiny!');
    expect(card).toHaveTextContent('Mẹo câu.');
    expect(card).toHaveTextContent('Explains the whole line');
    expect(within(card).getByText('so tiny').parentElement).toHaveClass('aiHit');
    // The point about the clicked word comes first.
    expect(within(card).getByText('drive far').parentElement).not.toHaveClass('aiHit');
    expect([...card.querySelectorAll('.aiPoint')].map((el) => el.firstChild!.textContent)).toEqual(['so tiny', 'drive far']);
    expect(card).toHaveTextContent(`${FREE.aiExplains - 1} of ${FREE.aiExplains} AI explain tries left · one-time, not daily`);
    fireEvent.click(within(card).getByRole('button', { name: 'Back to the word' }));
    // "Also at" plays the other sentence.
    fireEvent.click(within(card).getByRole('button', { name: 'Also at 0:00' }));
    expect(screen.queryByRole('dialog', { name: 'Word: tiny' })).not.toBeInTheDocument();
    expect(yt().calls).toContain('seek:0');
  });

  it('closes the card with Escape and a click outside, resuming playback', async () => {
    const { container } = await mount();
    await startPlaying();
    fireEvent.click(within(container.querySelector('.caps')!).getByText('drive'));
    act(() => yt().emit(2));
    const card = screen.getByRole('dialog', { name: 'Word: drive' });
    expect(card).toHaveTextContent('verb');
    expect(within(card).queryByRole('button', { name: /Pronunciation tip/ })).not.toBeInTheDocument();
    // Another word swaps the card without resuming.
    fireEvent.click(within(container.querySelector('.caps')!).getByText('so'));
    expect(screen.getByRole('dialog', { name: 'Word: so' })).toHaveTextContent('Not in the Solo Tube dictionary yet');
    expect(screen.getByRole('dialog', { name: 'Word: so' })).toHaveTextContent('nhỏ đến mức');
    const calls = yt().calls.length;
    await press('Escape');
    expect(screen.queryByRole('dialog', { name: /Word/ })).not.toBeInTheDocument();
    expect(yt().calls.slice(calls)).toEqual([expect.stringMatching(/^seek:1\.\d+$/), 'play']);
    // Click outside.
    fireEvent.click(within(container.querySelector('.caps')!).getByText('tiny'));
    fireEvent.pointerDown(screen.getByRole('dialog', { name: 'Word: tiny' }));
    expect(screen.getByRole('dialog', { name: 'Word: tiny' })).toBeInTheDocument();
    fireEvent.pointerDown(document.body);
    expect(screen.queryByRole('dialog', { name: 'Word: tiny' })).not.toBeInTheDocument();
    // Escape with no card does nothing.
    await press('Escape');
  });

  it('enforces the free lookup, saved word and AI explain limits', async () => {
    const day = '2026-12-19';
    const lemmas = Array.from({ length: FREE.lookupsPerDay }, (_, i) => `w${i}`);
    const words = Array.from({ length: FREE.savedWords }, (_, i) => ({ lemma: `s${i}`, word: `s${i}`, videoId: V2.id, t: 0, en: '', vi: '', savedAt: 1 }));
    localStorage.setItem('solotube.learner.v1', JSON.stringify({ lookups: { day, lemmas }, words, aiUsed: FREE.aiExplains }));
    resetLearnerStoreForTests();
    const { container } = await mount();
    await startPlaying();
    fireEvent.click(within(container.querySelector('.caps')!).getByText('tiny'));
    let card = screen.getByRole('dialog', { name: 'Word: tiny' });
    expect(card).toHaveTextContent('You’ve used today’s 20 free lookups');
    const left = untilMidnight(new Date());
    expect(card).toHaveTextContent(`New lookups at midnight · in ${left.h} h ${left.m} min`);
    expect(card).not.toHaveTextContent('nghĩa tiny');
    expect(within(card).getByRole('link', { name: /Notify me/ })).toHaveAttribute('href', 'https://solotube-landing.web.app/#pricing');
    // The list is full too: Manage words instead of a Save that can't work.
    expect(within(card).queryByRole('button', { name: 'Save word' })).not.toBeInTheDocument();
    expect(within(card).getByRole('link', { name: 'Manage words' })).toHaveAttribute('href', '/words');
    await press('Escape');
    // A word looked up earlier today opens normally ("again"), but the list is full.
    learnerStore().update((s) => ({ ...s, lookups: { day, lemmas: [...lemmas.slice(1), 'drive'] } }));
    fireEvent.click(within(container.querySelector('.caps')!).getByText('drive'));
    card = screen.getByRole('dialog', { name: 'Word: drive' });
    expect(card).toHaveTextContent('Your word list is full');
    expect(within(card).getByRole('link', { name: 'Manage words' })).toHaveAttribute('href', '/words');
    // AI explain spent: open via a saved word with room.
    act(() => learnerStore().update((s) => ({ ...s, words: s.words.slice(1) })));
    fireEvent.click(within(card).getByRole('button', { name: 'AI explain' }));
    expect(card).toHaveTextContent('You’ve used your AI explain tries');
    expect(fetchMock).toHaveBeenCalledTimes(1);
  });

  it('runs the learning controls and keyboard shortcuts', async () => {
    const { container } = await mount();
    await startPlaying();
    const bar = screen.getByRole('toolbar', { name: 'Learning controls' });
    const btn = (name: RegExp) => within(bar).getByRole('button', { name });
    fireEvent.click(btn(/^Next sentence/));
    expect(yt().calls.at(-1)).toBe('seek:5');
    fireEvent.click(btn(/^Previous sentence/));
    fireEvent.click(btn(/^Playback speed/));
    expect(btn(/^Playback speed/)).toHaveTextContent('1.25x');
    expect(yt().calls).toContain('rate:1.25');
    await press('[');
    await press('[');
    expect(learnerStore().get().settings.rate).toBe(0.9);
    await press(']');
    expect(learnerStore().get().settings.rate).toBe(1);
    fireEvent.click(btn(/^Loop sentence/));
    expect(btn(/^Loop sentence/)).toHaveAttribute('aria-pressed', 'true');
    await press('r');
    expect(btn(/^Loop sentence/)).toHaveAttribute('aria-pressed', 'false');
    fireEvent.click(btn(/^Pause after each sentence/));
    expect(learnerStore().get().settings.autoPause).toBe(true);
    await press('a');
    expect(learnerStore().get().settings.autoPause).toBe(false);
    fireEvent.click(btn(/^English subtitles/));
    expect(container.querySelector('.caps .en')).toBeNull();
    await press('e');
    fireEvent.click(btn(/^Vietnamese subtitles/));
    expect(container.querySelector('.caps .vi')).toBeNull();
    await press('v');
    expect(container.querySelector('.caps .vi')).not.toBeNull();
    // C and the CC button turn both off and on.
    await press('c');
    expect(container.querySelector('.caps')).toBeNull();
    fireEvent.click(screen.getByRole('button', { name: 'Subtitles (c)' }));
    expect(container.querySelector('.caps')).not.toBeNull();
    await press('m');
    expect(yt().calls.at(-1)).toBe('mute');
    fireEvent.click(screen.getByRole('button', { name: 'Unmute (m)' }));
    expect(yt().calls.at(-1)).toBe('unmute');
    await press('t');
    expect(container.querySelector('.theater')).not.toBeNull();
    fireEvent.click(screen.getByRole('button', { name: 'Default view (t)' }));
    expect(container.querySelector('.theater')).toBeNull();
    await press('ArrowRight');
    await press('ArrowLeft');
    await press('k');
    expect(yt().calls.at(-1)).toBe('pause');
    await press('x');
    // Keys inside a field are ignored; Space on a button presses the button.
    const input = screen.getAllByRole('searchbox')[0]!;
    const before = yt().calls.length;
    await press('k', input);
    await press(' ', btn(/^Loop sentence/));
    expect(yt().calls.length).toBe(before);
    // ? and the keyboard button open the shortcuts.
    await press('?');
    const sheet = screen.getByRole('dialog', { name: 'Keyboard shortcuts' });
    expect(sheet).toHaveTextContent('Save the word you looked up');
    fireEvent.click(within(sheet).getByRole('button', { name: 'Close (Esc)' }));
    fireEvent.click(btn(/^Keyboard shortcuts/));
    expect(screen.getByRole('dialog', { name: 'Keyboard shortcuts' })).toBeInTheDocument();
  });

  it('seeks with the bar by pointer and keyboard', async () => {
    await mount();
    await startPlaying();
    const bar = screen.getByRole('slider', { name: 'Seek' });
    vi.spyOn(bar, 'getBoundingClientRect').mockReturnValue({ left: 0, width: 300, top: 0, height: 10, right: 300, bottom: 10, x: 0, y: 0, toJSON: () => ({}) });
    fireEvent.pointerDown(bar, { clientX: 30, pointerId: 1 });
    fireEvent.pointerMove(bar, { clientX: 60 });
    expect(bar).toHaveAttribute('aria-valuenow', '60');
    fireEvent.pointerUp(bar, { clientX: 90 });
    expect(yt().calls.at(-1)).toBe('seek:90');
    fireEvent.pointerMove(bar, { clientX: 120 });
    fireEvent.pointerUp(bar, { clientX: 120 });
    expect(yt().calls.at(-1)).toBe('seek:90');
    fireEvent.pointerDown(bar, { clientX: 30, pointerId: 1 });
    fireEvent.pointerCancel(bar);
    fireEvent.keyDown(bar, { key: 'ArrowRight' });
    expect(yt().calls.at(-1)).toBe('seek:95');
    fireEvent.keyDown(bar, { key: 'PageDown' });
    fireEvent.keyDown(bar, { key: 'Home' });
    expect(yt().calls.at(-1)).toBe('seek:0');
    fireEvent.keyDown(bar, { key: 'End' });
    expect(yt().calls.at(-1)).toBe('seek:299.5');
    fireEvent.keyDown(bar, { key: 'a' });
    fireEvent.click(bar);
  });

  it('switches to the transcript and follows along', async () => {
    const scrollTo = vi.fn();
    Element.prototype.scrollTo = scrollTo;
    await mount();
    await startPlaying();
    fireEvent.click(screen.getByRole('tab', { name: /Transcript/ }));
    const list = document.querySelector('.trList')!;
    expect(list.querySelectorAll('.tline')).toHaveLength(4);
    expect(list.querySelector('.cur')).toHaveTextContent('so tiny');
    expect(scrollTo).toHaveBeenCalled();
    // One Tab stop (the current line); ↑ ↓ move between lines, leaving resets it.
    const stamps = () => [...list.querySelectorAll<HTMLElement>('.ts')];
    expect(stamps().map((b) => b.tabIndex)).toEqual([-1, 0, -1, -1]);
    fireEvent.keyDown(stamps()[1]!, { key: 'ArrowDown' });
    expect(stamps()[2]).toHaveFocus();
    expect(stamps().map((b) => b.tabIndex)).toEqual([-1, -1, 0, -1]);
    fireEvent.keyDown(stamps()[2]!, { key: 'ArrowUp' });
    fireEvent.keyDown(stamps()[1]!, { key: 'ArrowUp' });
    fireEvent.keyDown(stamps()[0]!, { key: 'ArrowUp' });
    expect(stamps()[0]).toHaveFocus();
    fireEvent.keyDown(stamps()[0]!, { key: 'x' });
    fireEvent.keyDown(list, { key: 'ArrowDown' });
    fireEvent.blur(stamps()[0]!, { relatedTarget: stamps()[2] });
    expect(stamps()[0]!.tabIndex).toBe(0);
    fireEvent.blur(stamps()[0]!, { relatedTarget: document.body });
    expect(stamps().map((b) => b.tabIndex)).toEqual([-1, 0, -1, -1]);
    fireEvent.click(screen.getByText('0:05'));
    expect(yt().calls.at(-1)).toBe('seek:5');
    fireEvent.click(list.querySelectorAll('.tline')[3]!);
    expect(yt().calls.at(-1)).toBe('seek:8');
    // Scrolling by hand stops following until "Jump to current".
    fireEvent.wheel(list);
    fireEvent.click(screen.getByRole('button', { name: /Jump to current/ }));
    // Scroll events alone (our own smooth scrolls, lines growing) never stop following.
    await tick(1000);
    fireEvent.scroll(list);
    expect(screen.queryByRole('button', { name: /Jump to current/ })).not.toBeInTheDocument();
    // A press on a line is not a scroll; on the scrollbar (the list itself) it is.
    fireEvent.pointerDown(list.querySelector('.tline')!);
    expect(screen.queryByRole('button', { name: /Jump to current/ })).not.toBeInTheDocument();
    fireEvent.pointerDown(list);
    fireEvent.click(screen.getByRole('button', { name: /Jump to current/ }));
    fireEvent.keyDown(list, { key: 'PageDown' });
    fireEvent.click(screen.getByRole('button', { name: /Jump to current/ }));
    fireEvent.touchMove(list);
    fireEvent.click(screen.getByRole('switch', { name: 'Follow along' }));
    expect(learnerStore().get().settings.followAlong).toBe(false);
    // Transcript EN / VI and the loop button on the current line.
    const head = document.querySelector('.trh')!;
    fireEvent.click(within(head as HTMLElement).getByRole('button', { name: 'English subtitles' }));
    expect(learnerStore().get().settings.showEn).toBe(false);
    fireEvent.click(within(head as HTMLElement).getByRole('button', { name: 'Vietnamese subtitles' }));
    fireEvent.click(screen.getByRole('button', { name: 'Loop this sentence' }));
    expect(screen.getByRole('button', { name: 'Loop this sentence' })).toHaveAttribute('aria-pressed', 'true');
    // Word in the transcript.
    fireEvent.click(within(head as HTMLElement).getByRole('button', { name: 'English subtitles' }));
    fireEvent.click(within(list as HTMLElement).getAllByText('Resources')[0]!);
    expect(screen.getByRole('dialog', { name: 'Word: Resources' })).toHaveTextContent('noun · plural of resource');
    // Up next tab and autoplay switch.
    fireEvent.click(screen.getByRole('switch', { name: 'Autoplay' }));
    expect(learnerStore().get().settings.autoplay).toBe(false);
    fireEvent.click(screen.getByRole('tab', { name: 'Up next' }));
    fireEvent.click(screen.getByRole('button', { name: 'Clips' }));
    expect(screen.getAllByText('Clip k4').length).toBeGreaterThan(0);
    fireEvent.click(screen.getByRole('button', { name: 'At your level' }));
    fireEvent.click(screen.getByRole('button', { name: 'From Channel One' }));
    expect(screen.queryByText('Clip k4')).not.toBeInTheDocument();
  });

  it('follows the channel, saves and shares the video, and lists its words', async () => {
    Object.assign(navigator, { clipboard: { writeText: vi.fn(() => Promise.resolve()) } });
    await mount({ locale: 'vi' });
    fireEvent.click(screen.getByRole('button', { name: 'Theo dõi' }));
    expect(learnerStore().get().follows).toEqual(['ch1']);
    fireEvent.click(screen.getByRole('button', { name: 'Đang theo dõi' }));
    expect(learnerStore().get().follows).toEqual([]);
    fireEvent.click(screen.getByRole('button', { name: 'Lưu' }));
    expect(learnerStore().get().savedVideos).toEqual([V1.id]);
    fireEvent.click(screen.getByRole('button', { name: 'Đã lưu' }));
    await act(async () => void fireEvent.click(screen.getByRole('button', { name: 'Chia sẻ' })));
    expect(navigator.clipboard.writeText).toHaveBeenCalledWith(
      `http://localhost:3000/vi/watch/${V1.id}`.replace('http://localhost:3000', window.location.origin),
    );
    // Words in this video.
    fireEvent.click(screen.getByRole('button', { name: 'Từ trong video' }));
    const dlg = screen.getByRole('dialog', { name: 'Từ trong video' });
    fireEvent.click(within(dlg).getByRole('button', { name: 'Lưu từ: resource' }));
    expect(learnerStore().get().words[0]).toMatchObject({ lemma: 'resource', t: 5 });
    fireEvent.click(within(dlg).getByRole('button', { name: 'Bỏ khỏi Từ vựng: resource' }));
    fireEvent.click(within(dlg).getByRole('button', { name: 'Đóng (Esc)' }));
    // A new-word chip saves too, and the about panel expands.
    fireEvent.click(screen.getByRole('button', { name: 'Lưu từ: natural' }));
    expect(learnerStore().get().words[0]!.lemma).toBe('natural');
    fireEvent.click(screen.getByRole('button', { name: 'Xem thêm' }));
    fireEvent.click(screen.getByRole('button', { name: 'Thu gọn' }));
  });

  it('autoplays the next video at the end, with cancel, replay and play now', async () => {
    const { container } = await mount();
    await startPlaying();
    act(() => yt().emit(0));
    expect(screen.getByText('Up next in 5')).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Cancel' }));
    expect(container.querySelector('.end')).toHaveTextContent('Up next');
    fireEvent.click(screen.getByRole('button', { name: 'Replay' }));
    expect(yt().calls.slice(-2)).toEqual(['seek:0', 'play']);
    act(() => yt().emit(1));
    expect(container.querySelector('.end')).toBeNull();
    act(() => yt().emit(0));
    fireEvent.click(screen.getByRole('button', { name: 'Play now' }));
    expect(router().push).toHaveBeenCalledWith(`/watch/${V2.id}`);
    act(() => yt().emit(1));
    act(() => yt().emit(0));
    for (let i = 0; i < 6; i++) await tick(1000);
    expect(router().push).toHaveBeenCalledTimes(2);
  });

  it('shows the unavailable state and the no-subtitles state', async () => {
    await mount({ cues: [] });
    act(() => yt().ready());
    act(() => yt().error(150));
    expect(screen.getByRole('alert')).toHaveTextContent('This video can’t be played on Solo Tube');
    expect(screen.getByRole('link', { name: /Watch a similar video/ })).toHaveAttribute('href', `/watch/${V2.id}`);
    expect(screen.getByRole('link', { name: 'Open on YouTube' })).toHaveAttribute('href', `https://www.youtube.com/watch?v=${V1.id}`);
    expect(screen.getByText('This video has no subtitles yet')).toBeInTheDocument();
    expect(screen.getByRole('tab', { name: /Transcript/ })).toBeDisabled();
    expect(screen.queryByRole('button', { name: 'Words in this video' })).not.toBeInTheDocument();
    const bar = screen.getByRole('toolbar', { name: 'Learning controls' });
    expect(within(bar).getByRole('button', { name: /^English subtitles/ })).toBeDisabled();
    expect(within(bar).getByRole('button', { name: /^Previous sentence/ })).toBeDisabled();
    expect(within(bar).queryByText(/Sentence/)).not.toBeInTheDocument();
    for (const k of ['r', 'a', 'e', 'v', 'c']) await press(k);
    expect(learnerStore().get().settings).toMatchObject({ showEn: true, showVi: true, autoPause: false });
  });

  it('makes the player again from the same moment when YouTube stops sending the video', async () => {
    await mount();
    await startPlaying();
    yt().t = 200;
    await tick(300);
    for (let i = 0; i < 2; i++) {
      const before = yt();
      act(() => before.error(5));
      await flush();
      expect(yt()).not.toBe(before);
      expect(Number(yt().vars.start)).toBeGreaterThan(100);
      expect(screen.queryByRole('alert')).not.toBeInTheDocument();
      act(() => yt().ready());
      expect(yt().calls).toContain('play');
    }
    // A third time in a row: the error shows, with Retry from the same moment.
    act(() => yt().error(5));
    expect(screen.getByRole('alert')).toHaveTextContent('The video stopped loading');
    const last = yt();
    fireEvent.click(within(screen.getByRole('alert')).getByRole('button', { name: 'Retry' }));
    await flush();
    expect(yt()).not.toBe(last);
    act(() => yt().ready());
    expect(yt().calls).toContain('play');
  });

  it('offers a retry when YouTube cannot load or the network drops', async () => {
    uninstall();
    stubNetwork({ ok: false });
    await mount();
    const script = document.head.querySelector('script[src*="iframe_api"]')!;
    await act(async () => void script.dispatchEvent(new Event('error')));
    expect(screen.getByRole('alert')).toHaveTextContent('You’re offline');
    uninstall = installFakeYt();
    fireEvent.click(within(screen.getByRole('alert')).getByRole('button', { name: 'Retry' }));
    await flush();
    expect(screen.queryByRole('alert')).not.toBeInTheDocument();
    // The dictionary failed to load: words still open, as "not in the dictionary".
    await startPlaying();
    fireEvent.click(within(document.querySelector('.caps')!).getByText('tiny'));
    expect(screen.getByRole('dialog', { name: 'Word: tiny' })).toHaveTextContent('Not in the Solo Tube dictionary yet');
    // Offline toast.
    const online = vi.spyOn(navigator, 'onLine', 'get').mockReturnValue(false);
    act(() => void window.dispatchEvent(new Event('offline')));
    const toast = screen.getByText('The video and word lookups will continue when you’re back online.').closest('.toast')!;
    fireEvent.click(within(toast as HTMLElement).getByRole('button', { name: 'Retry' }));
    expect(screen.getByText(/back online/)).toBeInTheDocument();
    online.mockReturnValue(true);
    fireEvent.click(within(toast as HTMLElement).getByRole('button', { name: 'Retry' }));
    expect(screen.queryByText(/back online/)).not.toBeInTheDocument();
    online.mockRestore();
  });

  it('resumes where the learner left off and remembers progress', async () => {
    localStorage.setItem(
      'solotube.learner.v1',
      JSON.stringify({ progress: { [V1.id]: { t: 120, dur: 300, at: 1 } }, settings: { rate: 1.25, autoPause: true } }),
    );
    resetLearnerStoreForTests();
    await mount();
    expect(yt().vars.start).toBe(118);
    act(() => yt().ready());
    expect(document.querySelector('iframe')!.tabIndex).toBe(-1);
    expect(yt().calls).toContain('rate:1.25');
    act(() => yt().emit(1));
    yt().t = 130;
    await tick(10_500);
    expect(learnerStore().get().progress[V1.id]!.t).toBeGreaterThan(125);
    expect(Object.values(learnerStore().get().minutes)[0]).toBeGreaterThan(0);
  });

  it('saves the position when the tab is hidden or closed', async () => {
    await mount();
    act(() => yt().ready());
    act(() => yt().emit(1));
    yt().t = 40;
    const vis = vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('visible');
    act(() => void document.dispatchEvent(new Event('visibilitychange')));
    expect(learnerStore().get().progress[V1.id]).toBeUndefined();
    vis.mockReturnValue('hidden');
    act(() => void document.dispatchEvent(new Event('visibilitychange')));
    expect(learnerStore().get().progress[V1.id]!.t).toBe(40);
    vis.mockRestore();
    yt().t = 55;
    act(() => void window.dispatchEvent(new Event('pagehide')));
    expect(learnerStore().get().progress[V1.id]!.t).toBe(55);
  });

  it('starts at the time in a ?t= link', async () => {
    window.history.replaceState(null, '', '/watch/x?t=42');
    await mount();
    expect(yt().vars.start).toBe(42);
    window.history.replaceState(null, '', '/');
  });

  it('starts from the beginning of a finished or barely started video', async () => {
    localStorage.setItem('solotube.learner.v1', JSON.stringify({ progress: { [V1.id]: { t: 299, dur: 300, at: 1 } } }));
    resetLearnerStoreForTests();
    await mount();
    expect(yt().vars.start).toBeUndefined();
  });
});

describe('Watch page (phone and tablet)', () => {
  it('crops YouTube to the video: its UI falls outside the box, the picture fills it', async () => {
    const rect = vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockReturnValue({ width: 800, height: 450 } as DOMRect);
    const { container } = await mount();
    const yt = container.querySelector<HTMLElement>('.player .yt')!;
    expect(yt.style).toMatchObject({ left: '0px', top: '-113px', width: '800px', height: '676px' });
    // A moment later, a 1 px nudge makes YouTube lay its picture out again.
    await tick(400);
    expect(yt.style.height).toBe('677px');
    await tick(100);
    expect(yt.style.height).toBe('676px');
    rect.mockRestore();
  });

  it('keeps the same player, playing, when the layout swaps between phone and desktop', async () => {
    const m = mockMedia(() => false);
    const { container } = await mount();
    await startPlaying();
    const first = yt();
    act(() => m.change((q) => q.includes('(max-width: 699px)')));
    await flush();
    // Turning a phone or resizing past 700 px: same player, still playing (iOS would refuse
    // to start a new one without a tap).
    expect(yt()).toBe(first);
    expect(container.querySelector('.player')).toHaveAttribute('data-state', 'playing');
    act(() => m.change(() => false));
    await flush();
    expect(yt()).toBe(first);
    m.restore();
  });

  it('makes the player again in a new element, carrying on from the same moment', async () => {
    // A stand-in page whose player element is replaced (key change), as a layout swap would.
    let swap: (k: number) => void = () => {};
    function Page() {
      const [k, setK] = useState(0);
      swap = setK;
      const p = usePlayer({ videoId: V1.id, cues: CUES, duration: 300, startAt: 0, rate: 1, autoPause: false, hooks: {} });
      return (
        <div key={k}>
          <div ref={p.host} />
          <button type="button" onClick={() => p.session?.play()}>
            go
          </button>
        </div>
      );
    }
    renderPage(<Page />);
    await flush();
    act(() => yt().ready());
    fireEvent.click(screen.getByRole('button', { name: 'go' }));
    act(() => yt().emit(1));
    yt().t = 42;
    await tick(200);
    act(() => swap(1));
    await flush();
    expect(yt().vars.start).toBe(42);
    // Swapped once more before that player was ready: the next one still starts at 42 and plays.
    act(() => swap(2));
    await flush();
    expect(yt().vars.start).toBe(42);
    act(() => yt().ready());
    expect(yt().calls).toContain('play');
    // Paused: the next one stays paused at the same moment.
    act(() => yt().emit(2));
    act(() => swap(3));
    await flush();
    act(() => yt().ready());
    expect(yt().calls).not.toContain('play');
  });

  it('plays a new video by itself once the page has been used, not on a first visit', async () => {
    vi.stubGlobal('navigator', { ...navigator, userActivation: { hasBeenActive: true } });
    // Opened from its own URL: it waits for Play.
    await mount();
    act(() => yt().ready());
    expect(yt().calls).not.toContain('play');
    cleanup();
    // Reached from another page of the app.
    const nav = vi.spyOn(performance, 'getEntriesByType').mockReturnValue([{ name: 'http://localhost/elsewhere' } as PerformanceEntry]);
    await mount();
    act(() => yt().ready());
    expect(yt().calls).toContain('play');
    cleanup();
    // A browser without the user activation API waits for Play.
    vi.stubGlobal('navigator', { ...navigator, userActivation: undefined });
    await mount();
    act(() => yt().ready());
    expect(yt().calls).not.toContain('play');
    nav.mockRestore();
  });

  it('uses tabs, a bottom-sheet word card and touch controls on phones', async () => {
    const m = mockMedia((q) => q.includes('(max-width: 699px)') || q.includes('hover: none'));
    const { container } = await mount();
    await startPlaying();
    // Touch: a tap shows the controls first, the next tap pauses.
    await tick(3000);
    expect(container.querySelector('.idle')).not.toBeNull();
    fireEvent.pointerUp(container.querySelector('.tap')!, { pointerType: 'touch' });
    expect(yt().calls.at(-1)).not.toBe('pause');
    fireEvent.pointerUp(container.querySelector('.tap')!, { pointerType: 'touch' });
    expect(yt().calls.at(-1)).toBe('pause');
    // Save and Share the video from the channel row.
    fireEvent.click(screen.getByRole('button', { name: 'Save' }));
    expect(screen.getByRole('button', { name: 'Saved' })).toHaveAttribute('aria-pressed', 'true');
    expect(learnerStore().get().savedVideos).toContain(V1.id);
    expect(screen.getByRole('button', { name: 'Share' })).toBeInTheDocument();
    // Tabs.
    const tabs = screen.getAllByRole('tab');
    expect(tabs.map((t) => t.textContent)).toEqual(['Up next', 'Transcript', 'Words', 'About']);
    fireEvent.click(tabs[2]!);
    expect(screen.getByRole('button', { name: 'Save word: resource' })).toBeInTheDocument();
    fireEvent.click(tabs[3]!);
    expect(screen.getByText(/Rated by its words/)).toBeInTheDocument();
    fireEvent.click(tabs[1]!);
    expect(screen.queryByRole('heading', { level: 1 })).not.toBeInTheDocument();
    expect(screen.getByText('Tap any word to look it up')).toBeInTheDocument();
    // The word card is a bottom sheet with the tip open.
    fireEvent.click(screen.getByText('0:02'));
    await tick(300);
    fireEvent.click(within(container.querySelector('.caps')!).getByText('tiny'));
    const sheet = screen.getByRole('dialog', { name: 'Word: tiny' });
    expect(sheet).toHaveClass('wsheet');
    expect(sheet).toHaveTextContent('mẹo tiny');
    // The sheet has its own history entry: Back closes it and stays on the video.
    const push = vi.spyOn(window.history, 'pushState');
    const back = vi.spyOn(window.history, 'back').mockImplementation(() => {});
    act(() => window.dispatchEvent(new PopStateEvent('popstate')));
    expect(screen.queryByRole('dialog', { name: 'Word: tiny' })).not.toBeInTheDocument();
    expect(back).not.toHaveBeenCalled();
    act(() => window.dispatchEvent(new PopStateEvent('popstate')));
    fireEvent.click(within(container.querySelector('.caps')!).getByText('tiny'));
    expect(push).toHaveBeenCalledTimes(1);
    // Closing it another way takes the entry off again.
    fireEvent.click(within(screen.getByRole('dialog', { name: 'Word: tiny' })).getByRole('button', { name: /Close/ }));
    expect(back).toHaveBeenCalledTimes(1);
    push.mockRestore();
    back.mockRestore();
    m.restore();
  });

  it('places the word card under the video on tablets', async () => {
    const m = mockMedia(() => false);
    const { container } = await mount();
    await startPlaying();
    const player = container.querySelector('.player')!;
    vi.spyOn(player, 'getBoundingClientRect').mockReturnValue({
      left: 24,
      top: 80,
      width: 772,
      height: 434,
      right: 796,
      bottom: 514,
      x: 24,
      y: 80,
      toJSON: () => ({}),
    });
    fireEvent.click(within(container.querySelector('.caps')!).getByText('tiny'));
    const card = screen.getByRole('dialog', { name: 'Word: tiny' });
    expect(card).toHaveClass('pop');
    await tick(300);
    expect(card.style.top).toBe('524px');
    act(() => void window.dispatchEvent(new Event('resize')));
    m.restore();
  });
});

describe('Watch page edge cases', () => {
  const rect = (left: number, top: number, width: number, height: number) => ({
    left,
    top,
    width,
    height,
    right: left + width,
    bottom: top + height,
    x: left,
    y: top,
    toJSON: () => ({}),
  });

  it('handles a lone video and a channel missing from the library', async () => {
    const lone: Library = { videos: [V1], clips: [], channels: channelsOf([V1], []) };
    const { container, unmount } = await mount({ library: lone });
    expect(screen.getByText('Nothing here yet. Try All.')).toBeInTheDocument();
    await startPlaying();
    act(() => yt().emit(0));
    expect(container.querySelector('.end')).toBeNull();
    unmount();
    const stray = video('eeeeeeeeeee', { channel: { id: 'chX', title: 'Stray', thumbnailUrl: '' } });
    await mount({ video: stray });
    expect(screen.getByText('1 video · 0 clips on Solo Tube')).toBeInTheDocument();
  });

  it('works before the dictionary arrives, and with an empty or odd vocabulary', async () => {
    const m = mockMedia((q) => q.includes('(max-width: 699px)'));
    vi.stubGlobal(
      'fetch',
      vi.fn(() => new Promise(() => {})),
    );
    const first = await mount();
    await startPlaying();
    fireEvent.click(screen.getByRole('tab', { name: 'Words' }));
    expect(document.querySelector('.sk')).not.toBeNull();
    fireEvent.click(within(first.container.querySelector('.caps')!).getByText('tiny'));
    expect(screen.getByRole('dialog', { name: 'Word: tiny' })).toHaveTextContent('Not in the Solo Tube dictionary yet');
    first.unmount();
    m.restore();
    // No vocabulary for the level.
    stubNetwork({ dict: { ...RAW_DICT, vocab: [] } });
    const second = await mount();
    fireEvent.click(screen.getByRole('button', { name: 'Words in this video' }));
    expect(screen.getByText('No new words for your level in this video.')).toBeInTheDocument();
    await press('Escape');
    expect(screen.queryByRole('dialog', { name: 'Words in this video' })).not.toBeInTheDocument();
    second.unmount();
    // A word in the vocabulary that no sentence uses, saved with a full list.
    stubNetwork({
      dict: { ...RAW_DICT, entries: { ...RAW_DICT.entries, zebra: { ...RAW_DICT.entries.tiny, lemma: 'zebra' } }, vocab: [{ lemma: 'zebra', tier: 3, n: 1 }] },
    });
    await mount();
    fireEvent.click(screen.getByRole('button', { name: 'Save word: zebra' }));
    expect(learnerStore().get().words[0]).toMatchObject({ lemma: 'zebra', t: 0, en: '', vi: '' });
    const words = Array.from({ length: FREE.savedWords }, (_, i) => ({ lemma: `s${i}`, word: `s${i}`, videoId: V2.id, t: 0, en: '', vi: '', savedAt: 1 }));
    act(() => learnerStore().update((s) => ({ ...s, words })));
    fireEvent.click(screen.getByRole('button', { name: 'Save word: zebra' }));
    expect(screen.getByRole('status')).toHaveTextContent('Your word list is full');
  });

  it('explains once per video, and says when an explanation is missing', async () => {
    stubNetwork({ explain: null, ok: true });
    fetchMock.mockImplementation(async (url: string) =>
      url.includes('/dict/') ? { ok: true, json: async () => RAW_DICT } : { ok: false, status: 404, json: async () => null },
    );
    const { container } = await mount({ locale: 'vi' });
    await startPlaying();
    fireEvent.click(within(container.querySelector('.caps')!).getByText('tiny'));
    const card = screen.getByRole('dialog', { name: 'Từ: tiny' });
    fireEvent.click(within(card).getByRole('button', { name: 'AI giải thích' }));
    await flush();
    expect(card).toHaveTextContent('AI giải thích cho câu này chưa sẵn sàng.');
    fireEvent.click(within(card).getByRole('button', { name: 'Quay lại từ' }));
    fireEvent.click(within(card).getByRole('button', { name: 'AI giải thích' }));
    expect(fetchMock).toHaveBeenCalledTimes(2);
    await press('Escape');
    expect(learnerStore().get().aiUsed).toBe(2);
  });

  it('keeps going when audio cannot play, and links Vietnamese learners to the Vietnamese pricing', async () => {
    vi.stubGlobal(
      'Audio',
      class {
        play = () => Promise.reject(new Error('blocked'));
        pause = vi.fn();
      },
    );
    const lemmas = Array.from({ length: FREE.lookupsPerDay }, (_, i) => `w${i}`);
    localStorage.setItem('solotube.learner.v1', JSON.stringify({ lookups: { day: '2026-12-19', lemmas: lemmas.slice(1) } }));
    resetLearnerStoreForTests();
    const { container } = await mount({ locale: 'vi' });
    await startPlaying();
    fireEvent.click(within(container.querySelector('.caps')!).getByText('tiny'));
    const card = screen.getByRole('dialog', { name: 'Từ: tiny' });
    const us = within(card).getByRole('button', { name: 'Nghe giọng Mỹ' });
    fireEvent.click(us);
    await flush();
    expect(us).not.toHaveClass('audOn');
    await press('Escape');
    fireEvent.click(within(container.querySelector('.caps')!).getByText('drive'));
    const limited = screen.getByRole('dialog', { name: 'Từ: drive' });
    expect(within(limited).getByRole('link', { name: /Báo cho tôi/ })).toHaveAttribute('href', 'https://solotube-landing.web.app/vi#pricing');
  });

  it('reads odd AI explain data safely', () => {
    expect(toExplains(null).size).toBe(0);
    expect(toExplains({ items: 'x' }).size).toBe(0);
    const m = toExplains({ items: [{ i: 1, answer: { meaning: 'm', points: [null, { term: 't' }, { term: 't', explain: 'x', example: { en: 'e' } }] } }] });
    expect(m.get(1)).toEqual({ meaning: 'm', points: [{ term: 't', explain: 'x', example: { en: 'e', tr: '' } }], tip: '' });
  });

  it('goes full screen with the button, a double click and F', async () => {
    const req = vi.fn(() => Promise.resolve());
    const exit = vi.fn(() => Promise.resolve());
    Object.defineProperty(document, 'fullscreenEnabled', { configurable: true, value: true });
    Object.defineProperty(document, 'exitFullscreen', { configurable: true, value: exit });
    HTMLElement.prototype.requestFullscreen = req;
    const { container } = await mount();
    await startPlaying();
    fireEvent.click(screen.getByRole('button', { name: 'Full screen (f)' }));
    expect(req).toHaveBeenCalledTimes(1);
    Object.defineProperty(document, 'fullscreenElement', { configurable: true, value: container.querySelector('.player') });
    act(() => void document.dispatchEvent(new Event('fullscreenchange')));
    fireEvent.click(screen.getByRole('button', { name: 'Exit full screen (f)' }));
    expect(exit).toHaveBeenCalledTimes(1);
    fireEvent.doubleClick(container.querySelector('.tap')!);
    expect(exit).toHaveBeenCalledTimes(2);
    await press('f');
    expect(exit).toHaveBeenCalledTimes(3);
    Object.defineProperty(document, 'fullscreenElement', { configurable: true, value: null });
    // A refusal ("not granted") is swallowed, not an unhandled rejection.
    req.mockImplementationOnce(() => Promise.reject(new TypeError('not granted')));
    await press('f');
    expect(req).toHaveBeenCalledTimes(2);
    await act(async () => {});
    Object.defineProperty(document, 'fullscreenEnabled', { configurable: true, value: false });
    delete (HTMLElement.prototype as { requestFullscreen?: unknown }).requestFullscreen;
  });

  it('shows the word card inside the full-screen player, and closes it on ← →', async () => {
    const { container } = await mount();
    await startPlaying();
    const player = container.querySelector('.player')!;
    Object.defineProperty(document, 'fullscreenElement', { configurable: true, value: player });
    act(() => void document.dispatchEvent(new Event('fullscreenchange')));
    fireEvent.click(within(container.querySelector('.caps')!).getByText('tiny'));
    const card = screen.getByRole('dialog', { name: 'Word: tiny' });
    expect(player.contains(card)).toBe(true);
    // ← → go to another sentence: the card closes first.
    await press('ArrowRight', card);
    expect(screen.queryByRole('dialog', { name: 'Word: tiny' })).not.toBeInTheDocument();
    await press('ArrowLeft');
    await tick(300);
    // Safari's prefixed API, then leaving full screen: the card is back in the page.
    Object.defineProperty(document, 'fullscreenElement', { configurable: true, value: undefined });
    Object.defineProperty(document, 'webkitFullscreenElement', { configurable: true, value: player });
    act(() => void document.dispatchEvent(new Event('webkitfullscreenchange')));
    fireEvent.click(within(container.querySelector('.caps')!).getByText('tiny'));
    expect(player.contains(screen.getByRole('dialog', { name: 'Word: tiny' }))).toBe(true);
    await press('ArrowLeft', screen.getByRole('dialog', { name: 'Word: tiny' }));
    expect(screen.queryByRole('dialog', { name: 'Word: tiny' })).not.toBeInTheDocument();
    await press('ArrowRight');
    await tick(300);
    delete (document as { webkitFullscreenElement?: unknown }).webkitFullscreenElement;
    Object.defineProperty(document, 'fullscreenElement', { configurable: true, value: null });
    act(() => void document.dispatchEvent(new Event('fullscreenchange')));
    fireEvent.click(within(container.querySelector('.caps')!).getByText('tiny'));
    expect(player.contains(screen.getByRole('dialog', { name: 'Word: tiny' }))).toBe(false);
  });

  it('cannot go full screen where the browser does not allow it', async () => {
    const { container } = await mount();
    await startPlaying();
    expect(screen.queryByRole('button', { name: 'Full screen (f)' })).not.toBeInTheDocument();
    fireEvent.doubleClick(container.querySelector('.tap')!);
    await press('f');
  });

  it('toggles full screen with the WebKit API too', () => {
    const el = document.createElement('div') as HTMLDivElement & { webkitRequestFullscreen?: () => void };
    el.webkitRequestFullscreen = vi.fn();
    toggleFullscreen(el);
    expect(el.webkitRequestFullscreen).toHaveBeenCalled();
    const plain = document.createElement('div');
    toggleFullscreen(plain);
    const d = document as Document & { webkitFullscreenElement?: Element | null; webkitExitFullscreen?: () => void };
    d.webkitFullscreenElement = el;
    d.webkitExitFullscreen = vi.fn();
    const exit = document.exitFullscreen;
    Object.defineProperty(document, 'exitFullscreen', { configurable: true, value: undefined });
    toggleFullscreen(el);
    expect(d.webkitExitFullscreen).toHaveBeenCalled();
    delete d.webkitExitFullscreen;
    toggleFullscreen(el);
    Object.defineProperty(document, 'exitFullscreen', { configurable: true, value: exit });
    d.webkitFullscreenElement = null;
  });

  it('marks ads, and plays from the control row', async () => {
    const { container } = await mount();
    await startPlaying();
    yt().getVideoData = () => ({ video_id: 'zzzzzzzzzzz' });
    await tick(300);
    expect(screen.getByText('Ad')).toBeInTheDocument();
    expect(container.querySelector('.caps')).toBeNull();
    yt().getVideoData = () => ({ video_id: V1.id });
    await tick(300);
    const row = container.querySelector('.row')!;
    fireEvent.click(within(row as HTMLElement).getByRole('button', { name: 'Pause (k)' }));
    expect(yt().calls.at(-1)).toBe('pause');
  });

  it('shows the end card without a countdown when autoplay is off', async () => {
    localStorage.setItem('solotube.learner.v1', JSON.stringify({ settings: { autoplay: false } }));
    resetLearnerStoreForTests();
    const { container } = await mount();
    await startPlaying();
    act(() => yt().emit(0));
    expect(container.querySelector('.end')).toHaveTextContent('Up next');
    expect(screen.queryByRole('button', { name: 'Cancel' })).not.toBeInTheDocument();
  });

  it('shares with the system sheet on touch devices, and copes without a clipboard', async () => {
    const m = mockMedia((q) => q.includes('hover: none'));
    const shareFn = vi.fn(() => Promise.reject(new Error('cancelled')));
    Object.assign(navigator, { share: shareFn });
    const first = await mount();
    await act(async () => void fireEvent.click(screen.getByRole('button', { name: 'Share' })));
    expect(shareFn).toHaveBeenCalledWith(expect.objectContaining({ title: V1.title }));
    first.unmount();
    m.restore();
    delete (navigator as { share?: unknown }).share;
    Object.assign(navigator, { clipboard: undefined });
    const second = await mount();
    await act(async () => void fireEvent.click(screen.getByRole('button', { name: 'Share' })));
    expect(screen.getByRole('status')).toHaveTextContent('Link copied');
    second.unmount();
    Object.assign(navigator, { clipboard: { writeText: vi.fn(() => Promise.reject(new Error('denied'))) } });
    await mount();
    await act(async () => void fireEvent.click(screen.getByRole('button', { name: 'Share' })));
    expect(screen.getByRole('status')).toHaveTextContent('Link copied');
  });

  it('places the card inside a wide player, pointing down at the word', async () => {
    const w = vi.spyOn(HTMLElement.prototype, 'offsetWidth', 'get').mockReturnValue(340);
    const h = vi.spyOn(HTMLElement.prototype, 'offsetHeight', 'get').mockReturnValue(200);
    const { container } = await mount();
    await startPlaying();
    vi.spyOn(container.querySelector('.player')!, 'getBoundingClientRect').mockReturnValue(rect(0, 0, 1200, 675));
    vi.spyOn(container.querySelector('.caps')!, 'getBoundingClientRect').mockReturnValue(rect(100, 600, 1000, 60));
    const word = within(container.querySelector('.caps')!).getByText('tiny');
    vi.spyOn(word, 'getBoundingClientRect').mockReturnValue(rect(900, 610, 40, 30));
    fireEvent.click(word);
    expect(screen.getByRole('dialog', { name: 'Word: tiny' })).toHaveClass('arrowDown');
    w.mockRestore();
    h.mockRestore();
  });

  it('places the card beside the player on wide screens, even once the word is gone', async () => {
    const cw = vi.spyOn(document.documentElement, 'clientWidth', 'get').mockReturnValue(1280);
    const { container } = await mount();
    vi.spyOn(container.querySelector('.player')!, 'getBoundingClientRect').mockReturnValue(rect(24, 80, 800, 450));
    // No captions before playback starts; the word comes from the transcript, which then goes away.
    fireEvent.click(screen.getByRole('tab', { name: /Transcript/ }));
    fireEvent.click(within(document.querySelector('.trList') as HTMLElement).getAllByText('tiny')[0]!);
    const card = screen.getByRole('dialog', { name: 'Word: tiny' });
    expect(card).not.toHaveClass('arrowDown');
    expect(card).not.toHaveClass('arrowUp');
    expect(card.style.left).toBe('836px');
    fireEvent.click(screen.getByRole('tab', { name: 'Up next' }));
    act(() => void window.dispatchEvent(new Event('resize')));
    expect(card.style.top).toBe('80px');
    cw.mockRestore();
  });

  it('disables the transcript and words tabs on phones when there are no subtitles', async () => {
    const m = mockMedia((q) => q.includes('(max-width: 699px)'));
    await mount({ cues: [] });
    expect(screen.getByRole('tab', { name: 'Transcript' })).toBeDisabled();
    expect(screen.getByRole('tab', { name: 'Words' })).toBeDisabled();
    m.restore();
  });

  it('keeps the current line in view under the sticky player on phones', async () => {
    const m = mockMedia((q) => q.includes('(max-width: 699px)'));
    const scrollBy = vi.fn();
    vi.stubGlobal('scrollBy', scrollBy);
    const lines = vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockReturnValue(rect(0, 300, 390, 40));
    const { container } = await mount();
    // An own property: spying on the instance would reuse the prototype's spy.
    container.querySelector('.player')!.getBoundingClientRect = () => rect(0, 0, 390, 220);
    fireEvent.click(screen.getByRole('tab', { name: 'Transcript' }));
    await startPlaying();
    expect(scrollBy).not.toHaveBeenCalled();
    // The next line is hidden under the player: scroll it into view.
    lines.mockReturnValue(rect(0, 100, 390, 40));
    yt().t = 5.2;
    await tick(300);
    expect(scrollBy).toHaveBeenCalledWith({ top: 100 - 220 - 64, behavior: 'smooth' });
    m.restore();
  });

  it('does not stop following for its own scrolling', async () => {
    Element.prototype.scrollTo = vi.fn();
    await mount();
    await startPlaying();
    fireEvent.click(screen.getByRole('tab', { name: /Transcript/ }));
    fireEvent.scroll(document.querySelector('.trList')!);
    expect(screen.queryByRole('button', { name: /Jump to current/ })).not.toBeInTheDocument();
  });

  it('cleans up a player that YouTube readies after the page has gone', async () => {
    const first = await mount();
    const p = yt();
    first.unmount();
    act(() => p.ready());
    expect(p.destroyed).toBe(true);
    // Unmounted before the API loaded, or while it failed.
    renderPage(<WatchView video={V1} cues={CUES} library={LIB} />).unmount();
    await flush();
    uninstall();
    resetYouTubeApiForTests();
    const third = renderPage(<WatchView video={V1} cues={CUES} library={LIB} />);
    third.unmount();
    const script = document.head.querySelector('script[src*="iframe_api"]')!;
    await act(async () => void script.dispatchEvent(new Event('error')));
    uninstall = installFakeYt();
  });
});
