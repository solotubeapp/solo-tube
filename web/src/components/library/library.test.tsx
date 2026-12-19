import { act, fireEvent, screen, within } from '@testing-library/react';
import { renderToString } from 'react-dom/server';
import { I18nProvider } from '@/i18n';
import { resetClockForTests } from '@/lib/hooks/use-clock';
import { emptyState, type LearnerState } from '@/lib/store/learner';
import { learnerStore, resetLearnerStoreForTests } from '@/lib/store/store';
import { LIB, V1, V2, V3, V4 } from '@/test/fixtures';
import { renderPage } from '@/test/render';
import { clearHistory, followed, forget, historyGroups, savedItems } from './library-logic';
import { FollowingView, HistoryView, LibraryView, SavedView } from './LibraryViews';
import { SettingsView } from './SettingsView';

const NOW = new Date(2026, 11, 19, 10, 0, 0).getTime();
const HOUR = 3_600_000;
const DAY = 24 * HOUR;
const seed = (patch: Partial<LearnerState>) => learnerStore().update((s) => ({ ...s, ...patch }));

beforeEach(() => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'setInterval', 'clearTimeout', 'clearInterval', 'Date'], now: NOW });
});
afterEach(() => {
  resetLearnerStoreForTests();
  resetClockForTests();
  localStorage.clear();
  document.documentElement.className = '';
  window.history.replaceState(null, '', '/');
  vi.useRealTimers();
});

describe('library logic', () => {
  it('groups history by day, newest first, with how much was watched', () => {
    const progress = {
      [V1.id]: { t: 30, dur: 300, at: NOW - HOUR },
      [V2.id]: { t: 299, dur: 300, at: NOW - DAY },
      [V3.id]: { t: 10, dur: 0, at: NOW - 3 * DAY },
      [V4.id]: { t: 10, dur: 300, at: NOW - 3 * DAY - HOUR },
      gone: { t: 10, dur: 300, at: NOW },
    };
    const g = historyGroups(progress, LIB.videos, NOW);
    expect(g.map((x) => x.day)).toEqual(['today', 'yesterday', '2026-12-16']);
    expect(g[0]!.items[0]).toMatchObject({ video: V1, progress: 0.1 });
    expect(g[1]!.items[0]!.progress).toBe(1);
    expect(g[2]!.items.map((i) => [i.video.id, i.progress])).toEqual([
      // YouTube never reported a length: the catalog's stands in.
      [V3.id, 10 / V3.durationSec],
      [V4.id, 10 / 300],
    ]);
    const unknown = { ...V3, durationSec: 0 };
    expect(historyGroups({ [V3.id]: { t: 10, dur: 0, at: NOW } }, [unknown], NOW)[0]!.items[0]!.progress).toBe(0);
    const s = { ...emptyState(), progress };
    expect(Object.keys(forget(s, V1.id).progress)).not.toContain(V1.id);
    expect(clearHistory(s).progress).toEqual({});
  });

  it('saved items and followed channels skip what is gone', () => {
    const r = savedItems({ savedClips: ['k4', 'nope', 'k1'], savedVideos: [V2.id, 'nope'] }, LIB);
    expect(r.clips.map((c) => c.clip.id)).toEqual(['k4', 'k1']);
    expect(r.videos).toEqual([V2]);
    expect(savedItems({ savedClips: ['k1'], savedVideos: [] }, { clips: LIB.clips, videos: [] }).clips).toEqual([]);
    const f = followed({ follows: ['ch2', 'gone', 'ch1'] }, LIB);
    expect(f.channels.map((c) => c.id)).toEqual(['ch2', 'ch1']);
    expect(f.latest).toHaveLength(4);
    expect(f.latest.map((v) => v.publishedAt)).toEqual([...f.latest.map((v) => v.publishedAt)].sort().reverse());
  });
});

describe('library pages', () => {
  it('render a placeholder on the server', () => {
    for (const View of [HistoryView, SavedView, FollowingView, LibraryView, SettingsView]) {
      const html = renderToString(
        <I18nProvider locale="en">
          <View library={LIB} />
        </I18nProvider>,
      );
      expect(html).toContain('aria-label="Loading"');
    }
  });

  it('History: by day, remove one, clear all', () => {
    seed({
      progress: {
        [V1.id]: { t: 30, dur: 300, at: NOW - HOUR },
        [V2.id]: { t: 150, dur: 300, at: NOW - DAY },
        [V3.id]: { t: 300, dur: 300, at: NOW - 3 * DAY },
      },
    });
    renderPage(<HistoryView library={LIB} />);
    expect(screen.getByRole('heading', { level: 1, name: 'History' })).toBeInTheDocument();
    expect(screen.getByRole('heading', { name: 'Today' })).toBeInTheDocument();
    expect(screen.getByRole('heading', { name: 'Yesterday' })).toBeInTheDocument();
    expect(screen.getByRole('heading', { name: 'Wednesday, December 16' })).toBeInTheDocument();
    expect(screen.getByText(/90% left/)).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: `Remove from history: ${V2.title}` }));
    expect(learnerStore().get().progress[V2.id]).toBeUndefined();
    expect(screen.queryByRole('heading', { name: 'Yesterday' })).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Clear history' }));
    const dialog = screen.getByRole('dialog', { name: 'Clear watch history?' });
    fireEvent.click(within(dialog).getByRole('button', { name: 'Cancel' }));
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Clear history' }));
    fireEvent.click(within(screen.getByRole('dialog')).getByRole('button', { name: 'Clear' }));
    expect(learnerStore().get().progress).toEqual({});
    expect(screen.getByText('History cleared')).toBeInTheDocument();
    expect(screen.getByText(/Videos you watch show up here/)).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Browse videos' })).toHaveAttribute('href', '/');
    expect(screen.queryByRole('button', { name: 'Clear history' })).not.toBeInTheDocument();
  });

  it('History in Vietnamese names the day in Vietnamese', () => {
    seed({ progress: { [V3.id]: { t: 30, dur: 300, at: NOW - 3 * DAY } } });
    renderPage(<HistoryView library={LIB} />, { locale: 'vi' });
    expect(screen.getByRole('heading', { level: 2 })).toHaveTextContent(/16/);
  });

  it('Saved: clips and videos, remove with undo, tabs in the address', () => {
    seed({ savedClips: ['k4', 'k1'], savedVideos: [V2.id] });
    renderPage(<SavedView library={LIB} />);
    const clipsTab = screen.getByRole('button', { name: 'Clips · 2' });
    expect(clipsTab).toHaveAttribute('aria-pressed', 'true');
    expect(screen.getAllByRole('link', { name: 'Clip k4' })).toHaveLength(2);
    fireEvent.click(screen.getByRole('button', { name: 'Remove from saved: Clip k4' }));
    expect(learnerStore().get().savedClips).toEqual(['k1']);
    fireEvent.click(screen.getByRole('button', { name: 'Undo' }));
    expect(learnerStore().get().savedClips).toEqual(['k4', 'k1']);
    fireEvent.click(screen.getByRole('button', { name: 'Videos · 1' }));
    expect(window.location.search).toBe('?tab=videos');
    fireEvent.click(screen.getByRole('button', { name: `Remove from saved: ${V2.title}` }));
    expect(screen.getByText(/Save a video with Save under it/)).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Clips · 2' }));
    expect(window.location.search).toBe('');
    act(() => void seed({ savedClips: [] }));
    expect(screen.getByRole('link', { name: 'Find clips' })).toHaveAttribute('href', '/clips');
  });

  it('Saved opens on Videos from the address', () => {
    window.history.replaceState(null, '', '/saved?tab=videos');
    seed({ savedVideos: [V2.id] });
    renderPage(<SavedView library={LIB} />);
    expect(screen.getByRole('button', { name: 'Videos · 1' })).toHaveAttribute('aria-pressed', 'true');
  });

  it('Following: channels with unfollow, and their latest videos', () => {
    renderPage(<FollowingView library={LIB} />);
    expect(screen.getByText('Follow channels to see their new videos here.')).toBeInTheDocument();
    act(() => void seed({ follows: ['ch2'] }));
    expect(document.querySelector('main ul a')).toHaveAttribute('href', '/channel/ch2');
    expect(document.querySelector('main ul a')).toHaveTextContent('Channel Two');
    expect(screen.getByText('1 video')).toBeInTheDocument();
    expect(screen.getByRole('heading', { name: 'Latest from channels you follow' })).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Following' }));
    expect(learnerStore().get().follows).toEqual([]);
  });

  it('Library: words, shelves with View all, channels; empty lines when empty', () => {
    const { unmount } = renderPage(<LibraryView library={LIB} />);
    expect(screen.getByRole('link', { name: /Your words.*Save words from videos/ })).toHaveAttribute('href', '/words');
    expect(screen.queryByRole('link', { name: 'View all' })).not.toBeInTheDocument();
    expect(screen.getByText(/Follow channels to see/)).toBeInTheDocument();
    unmount();
    seed({
      words: [{ lemma: 'a', word: 'a', videoId: '', t: 0, en: '', vi: '', savedAt: 0 }],
      progress: { [V1.id]: { t: 30, dur: 300, at: NOW }, [V2.id]: { t: 300, dur: 300, at: NOW } },
      savedClips: ['k1'],
      savedVideos: [V3.id],
      follows: ['ch1'],
    });
    renderPage(<LibraryView library={LIB} />, { locale: 'vi' });
    expect(screen.getByRole('link', { name: /Từ vựng của bạn.*1 từ đã lưu · 1 từ cần ôn/ })).toBeInTheDocument();
    const all = screen.getAllByRole('link', { name: 'Xem tất cả' });
    expect(all.map((a) => a.getAttribute('href'))).toEqual(['/vi/history', '/vi/saved', '/vi/saved?tab=videos']);
    expect(document.querySelector('main ul a')).toHaveAttribute('href', '/vi/channel/ch1');
    expect(document.querySelector('main ul a')).toHaveTextContent('Channel One');
  });
});

describe('Settings', () => {
  it('changes level, subtitles, speed, playback and theme', () => {
    renderPage(<SettingsView library={LIB} />);
    const levels = screen.getByRole('radiogroup', { name: 'Your English level' });
    fireEvent.click(within(levels).getByRole('radio', { name: /C1/ }));
    expect(learnerStore().get().settings).toMatchObject({ level: 'C1', levelPicked: true });
    expect(within(levels).getByRole('radio', { name: /C1/ })).toHaveAttribute('aria-checked', 'true');
    const sw = (name: string) => screen.getByRole('switch', { name: new RegExp(name) });
    fireEvent.click(sw('English subtitles'));
    fireEvent.click(sw('Vietnamese subtitles'));
    fireEvent.click(sw('Pause after each sentence'));
    fireEvent.click(sw('Transcript follows'));
    fireEvent.click(sw('Play the next video'));
    expect(learnerStore().get().settings).toMatchObject({ showEn: false, showVi: false, autoPause: true, followAlong: false, autoplay: false });
    fireEvent.change(screen.getByRole('combobox', { name: 'Default speed' }), { target: { value: '0.75' } });
    expect(learnerStore().get().settings.rate).toBe(0.75);
    const theme = screen.getByRole('radiogroup', { name: 'Theme' });
    expect(within(theme).getByRole('radio', { name: 'Dark' })).toHaveAttribute('aria-checked', 'true');
    act(() => fireEvent.click(within(theme).getByRole('radio', { name: 'Light' })));
    expect(document.documentElement).toHaveClass('t-light');
    const lang = screen.getByRole('group', { name: 'Language of the site' });
    expect(within(lang).getByRole('link', { name: 'English' })).toHaveAttribute('aria-current', 'true');
    expect(within(lang).getByRole('link', { name: 'Tiếng Việt' })).toHaveAttribute('href', '/vi/settings');
    expect(screen.getByRole('link', { name: 'Terms of Use' })).toHaveAttribute('href', expect.stringMatching(/\/terms$/));
  });

  it('remembers the language picked, even when storage is off', () => {
    renderPage(<SettingsView library={LIB} />);
    const lang = screen.getByRole('group', { name: 'Language of the site' });
    fireEvent.click(within(lang).getByRole('link', { name: 'Tiếng Việt' }));
    expect(localStorage.getItem('st.lang')).toBe('vi');
    fireEvent.click(within(lang).getByRole('link', { name: 'English' }));
    expect(localStorage.getItem('st.lang')).toBe('en');
    const set = vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => {
      throw new Error('off');
    });
    expect(() => fireEvent.click(within(lang).getByRole('link', { name: 'Tiếng Việt' }))).not.toThrow();
    set.mockRestore();
  });

  it('clears everything on this browser after asking', () => {
    seed({ follows: ['ch1'] });
    renderPage(<SettingsView library={LIB} />, { locale: 'vi' });
    expect(screen.getByRole('link', { name: 'Điều khoản sử dụng' })).toHaveAttribute('href', expect.stringMatching(/\/vi\/terms$/));
    expect(within(screen.getByRole('group', { name: 'Ngôn ngữ của trang' })).getByRole('link', { name: 'Tiếng Việt' })).toHaveAttribute('aria-current', 'true');
    fireEvent.click(screen.getByRole('button', { name: 'Xoá mọi dữ liệu trên trình duyệt này' }));
    fireEvent.click(within(screen.getByRole('dialog')).getByRole('button', { name: 'Huỷ' }));
    expect(learnerStore().get().follows).toEqual(['ch1']);
    fireEvent.click(screen.getByRole('button', { name: 'Xoá mọi dữ liệu trên trình duyệt này' }));
    fireEvent.click(within(screen.getByRole('dialog')).getByRole('button', { name: 'Xoá' }));
    expect(learnerStore().get().follows).toEqual([]);
    expect(screen.getByText('Đã xoá mọi dữ liệu trên trình duyệt này')).toBeInTheDocument();
  });
});
