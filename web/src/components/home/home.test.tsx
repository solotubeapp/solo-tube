import { act, fireEvent, screen, within } from '@testing-library/react';
import { rateWord, saveProgress, setSettings, toggleIn, toggleWord } from '@/lib/store/learner';
import { GOOD } from '@/lib/words/fsrs';
import { learnerStore, resetLearnerStoreForTests } from '@/lib/store/store';
import { LIB, V1, V2, V3, V4, clip } from '@/test/fixtures';
import { renderPage } from '@/test/render';
import { Home } from './Home';
import { chipKey, clipShelf, filterVideos, homeChips, recommended } from './home-logic';

afterEach(() => {
  resetLearnerStoreForTests();
  localStorage.clear();
});

describe('home logic', () => {
  it('offers chips for the topics that have videos', () => {
    expect(homeChips([V1, V2]).map(chipKey)).toEqual(['all', 'level', 'following', 'topic:business', 'topic:tech', 'topic:travel', 'short', 'recent']);
  });

  it('filters the feed per chip', () => {
    const o = { level: 'B2' as const, follows: ['ch2'] };
    const ids = (c: Parameters<typeof filterVideos>[1]) => filterVideos(LIB.videos, c, o).map((v) => v.id);
    expect(ids({ kind: 'all' })).toEqual([V1.id, V2.id, V3.id, V4.id]);
    expect(ids({ kind: 'level' })).toEqual([V1.id, V2.id]);
    expect(ids({ kind: 'following' })).toEqual([V2.id]);
    expect(ids({ kind: 'topic', slug: 'business' })).toEqual([V1.id, V3.id]);
    expect(ids({ kind: 'topic', slug: 'nope' })).toEqual([]);
    expect(ids({ kind: 'short' })).toEqual([V1.id, V2.id, V3.id]);
    expect(ids({ kind: 'recent' })).toEqual([V4.id, V1.id, V2.id, V3.id]);
  });

  it('recommends unwatched videos at the level first', () => {
    expect(recommended(LIB.videos, 'B2', new Set([V2.id])).map((v) => v.id)).toEqual([V1.id, V3.id, V4.id, V2.id]);
  });

  it('varies the clip shelf', () => {
    expect(clipShelf([clip('a', 'v1'), clip('b', 'v1'), clip('c', 'v2')], 2).map((c) => c.id)).toEqual(['a', 'c']);
  });
});

describe('Home', () => {
  it('welcomes a new learner with popular videos and clips', () => {
    renderPage(<Home library={LIB} />);
    expect(screen.getByText('Popular on Solo Tube')).toBeInTheDocument();
    expect(screen.getAllByRole('link', { name: V1.title }).length).toBeGreaterThan(0);
    expect(screen.getAllByText(/CLIP/).length).toBeGreaterThan(0);
    // Picking a level opens the dialog and makes Home personal.
    fireEvent.click(screen.getByRole('button', { name: 'Pick my level' }));
    const dialog = screen.getByRole('dialog', { name: /level/i });
    expect(within(dialog).getByRole('radio', { name: /B2/ })).toHaveAttribute('aria-checked', 'true');
    fireEvent.click(within(dialog).getByRole('radio', { name: /B1/ }));
    expect(learnerStore().get().settings).toMatchObject({ level: 'B1', levelPicked: true });
    expect(screen.getByText(/Recommended/)).toBeInTheDocument();
    // The level button in the learning bar opens it again; Close closes it.
    fireEvent.click(screen.getByRole('button', { name: /Your level/ }));
    fireEvent.click(within(screen.getByRole('dialog')).getByRole('button', { name: 'Close' }));
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
  });

  it('shows the learning bar, Continue watching and words to review', () => {
    const now = Date.now();
    learnerStore().update((s) => saveProgress(s, V2.id, 60, 300, now));
    learnerStore().update((s) => saveProgress(s, 'zzzzzzzzzzz', 60, 300, now));
    learnerStore().update((s) => toggleWord(s, { lemma: 'tiny', word: 'tiny', videoId: V1.id, t: 0, en: 'a', vi: 'b' }, now).state);
    learnerStore().update((s) => ({ ...s, minutes: { ...s.minutes, [new Date(now).toISOString().slice(0, 10)]: 120 } }));
    renderPage(<Home library={LIB} />);
    expect(screen.getByText('Continue watching')).toBeInTheDocument();
    expect(screen.getByText(/80% left/)).toBeInTheDocument();
    expect(screen.getByText('1 word to review')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: /Review now/ })).toHaveAttribute('href', '/words');
  });

  it('says the learner is caught up when saved words are not due yet', () => {
    const now = Date.now();
    for (const lemma of ['tiny', 'huge']) {
      learnerStore().update((s) => toggleWord(s, { lemma, word: lemma, videoId: V1.id, t: 0, en: 'a', vi: 'b' }, now).state);
      learnerStore().update((s) => rateWord(s, lemma, GOOD, now));
    }
    renderPage(<Home library={LIB} />);
    expect(screen.getByText('All caught up')).toBeInTheDocument();
    expect(screen.getByText('2 words saved')).toBeInTheDocument();
    expect(screen.queryByText('No words saved yet')).not.toBeInTheDocument();
    expect(screen.queryByRole('link', { name: /Review now/ })).not.toBeInTheDocument();
  });

  it('calls the shelf Popular when no video suits the level', () => {
    learnerStore().update((s) => setSettings(s, { levelPicked: true, level: 'A2' }));
    renderPage(<Home library={{ ...LIB, videos: [V4], clips: [] }} />);
    expect(screen.queryByText(/Recommended/)).not.toBeInTheDocument();
    expect(screen.getByText('Popular on Solo Tube')).toBeInTheDocument();
  });

  it('shows a learner with no progress but saved words, and a zero-length video', () => {
    learnerStore().update((s) => saveProgress(s, V2.id, 60, 0, Date.now()));
    learnerStore().update((s) => setSettings(s, { levelPicked: true }));
    renderPage(<Home library={{ ...LIB, clips: [] }} />);
    expect(screen.getByText('Continue watching')).toBeInTheDocument();
    expect(screen.getByText('No words saved yet')).toBeInTheDocument();
    expect(screen.queryByText(/CLIP/)).not.toBeInTheDocument();
  });

  it('filters by chips, with empty states', () => {
    renderPage(<Home library={LIB} />, { locale: 'vi' });
    fireEvent.click(screen.getByRole('button', { name: 'Đang theo dõi' }));
    expect(screen.getByText(/Theo dõi một kênh/)).toBeInTheDocument();
    act(() => void learnerStore().update((s) => toggleIn(s, 'follows', 'ch2')));
    expect(screen.getAllByRole('link', { name: V2.title }).length).toBeGreaterThan(0);
    fireEvent.click(screen.getByRole('button', { name: 'Khoa học' }));
    expect(screen.getAllByRole('link', { name: V4.title }).length).toBeGreaterThan(0);
    fireEvent.click(screen.getByRole('button', { name: 'Dưới 10 phút' }));
    expect(screen.queryAllByRole('link', { name: V4.title })).toHaveLength(0);
    renderPage(<Home library={{ videos: [V4], clips: [], channels: [] }} />);
    fireEvent.click(screen.getAllByRole('button', { name: 'Under 10 min' })[0]!);
    expect(screen.getByText('No videos here yet.')).toBeInTheDocument();
  });
});
