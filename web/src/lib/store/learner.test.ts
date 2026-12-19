import {
  addWatched,
  completeDictation,
  dictationLeft,
  dictationUsed,
  continueWatching,
  countLookup,
  dayOf,
  emptyState,
  FREE,
  isFinished,
  isSaved,
  lookupsToday,
  minutesToday,
  parseState,
  removeWord,
  saveProgress,
  setSettings,
  spendAiExplain,
  streak,
  toggleIn,
  toggleWord,
  dueCount,
  isDue,
  parseCard,
  rateWord,
} from './learner';
import { AGAIN, GOOD } from '@/lib/words/fsrs';

const NOW = new Date(2026, 11, 19, 10, 0, 0).getTime();
const DAY = 86_400_000;
const word = (lemma: string) => ({ lemma, word: lemma, videoId: 'v', t: 1, en: 'e', vi: 'v' });

describe('parseState', () => {
  it('defaults anything missing or broken', () => {
    expect(parseState(null)).toEqual(emptyState());
    expect(parseState('{nope')).toEqual(emptyState());
    expect(parseState('[1,2]')).toEqual(emptyState());
  });

  it('keeps valid values and drops invalid ones', () => {
    const s = parseState(
      JSON.stringify({
        settings: { level: 'c1', levelPicked: true, showEn: false, showVi: 'x', rate: 0, autoPause: true, followAlong: false, autoplay: false },
        words: [{ lemma: 'a', t: 2, savedAt: 5 }, { lemma: '' }, 'x', { lemma: 'b', word: 'bs', videoId: 'v', en: 'e', vi: 'v' }],
        lookups: { day: '2026-12-19', lemmas: ['a', 3] },
        aiUsed: 2,
        progress: { v1: { t: 10, dur: 100, at: 1 }, v2: { t: 'x' }, v3: 'y' },
        follows: ['c', 1],
        savedClips: ['k'],
        savedVideos: null,
        minutes: { '2026-12-19': 120, bad: -1, x: 'y' },
      }),
    );
    expect(s.settings).toEqual({ level: 'C1', levelPicked: true, showEn: false, showVi: true, rate: 1, autoPause: true, followAlong: false, autoplay: false });
    expect(s.words).toEqual([
      { lemma: 'a', word: 'a', videoId: '', t: 2, en: '', vi: '', savedAt: 5 },
      { lemma: 'b', word: 'bs', videoId: 'v', t: 0, en: 'e', vi: 'v', savedAt: 0 },
    ]);
    expect(s.lookups).toEqual({ day: '2026-12-19', lemmas: ['a'] });
    expect(s.aiUsed).toBe(2);
    expect(s.progress).toEqual({ v1: { t: 10, dur: 100, at: 1 } });
    expect(s.follows).toEqual(['c']);
    expect(s.savedClips).toEqual(['k']);
    expect(s.savedVideos).toEqual([]);
    expect(s.minutes).toEqual({ '2026-12-19': 120 });
  });
});

describe('lookups', () => {
  it('counts each word once a day up to the free limit', () => {
    let s = emptyState();
    expect(dayOf(NOW)).toBe('2026-12-19');
    const a = countLookup(s, 'a', NOW);
    expect(a.result).toBe('ok');
    s = a.state;
    expect(countLookup(s, 'a', NOW)).toEqual({ state: s, result: 'again' });
    expect(lookupsToday(s, NOW)).toBe(1);
    expect(lookupsToday(s, NOW + DAY)).toBe(0);
    s = { ...s, lookups: { day: dayOf(NOW), lemmas: Array.from({ length: FREE.lookupsPerDay }, (_, i) => `w${i}`) } };
    expect(countLookup(s, 'new', NOW).result).toBe('limit');
    expect(countLookup(s, 'new', NOW + DAY).result).toBe('ok');
  });
});

describe('saved words', () => {
  it('saves, removes and stops at the free limit', () => {
    let s = emptyState();
    const r1 = toggleWord(s, word('a'), NOW);
    expect(r1.result).toBe('saved');
    s = r1.state;
    expect(isSaved(s, 'a')).toBe(true);
    expect(s.words[0]?.savedAt).toBe(NOW);
    const r2 = toggleWord(s, word('a'), NOW);
    expect(r2.result).toBe('removed');
    expect(isSaved(r2.state, 'a')).toBe(false);
    s = { ...s, words: Array.from({ length: FREE.savedWords }, (_, i) => ({ ...word(`w${i}`), savedAt: 0 })) };
    expect(toggleWord(s, word('new'), NOW)).toEqual({ state: s, result: 'full' });
    expect(removeWord(s, 'w0').words).toHaveLength(FREE.savedWords - 1);
  });
});

describe('flashcards', () => {
  it('reads stored schedules, dropping damaged ones', () => {
    const card = { state: 2, step: null, stability: 3, difficulty: 5, due: NOW, lastReview: NOW - DAY, reps: 2, lapses: 0 };
    const s = parseState(
      JSON.stringify({
        words: [
          { lemma: 'a', card },
          { lemma: 'b', card: { state: 9, due: 1 } },
          { lemma: 'c', card: { state: 1, due: 'x' } },
          { lemma: 'd', card: { state: 1, due: 5, step: 'x', reps: 'y' } },
        ],
      }),
    );
    expect(s.words[0]!.card).toEqual(card);
    expect(s.words[1]!.card).toBeUndefined();
    expect(s.words[2]!.card).toBeUndefined();
    expect(s.words[3]!.card).toEqual({ state: 1, step: null, stability: null, difficulty: null, due: 5, lastReview: null, reps: 0, lapses: 0 });
    expect(parseCard(null)).toBeUndefined();
  });

  it('counts due words and schedules answers', () => {
    let s = toggleWord(toggleWord(emptyState(), word('a'), NOW).state, word('b'), NOW).state;
    expect(dueCount(s, NOW)).toBe(2);
    s = rateWord(s, 'a', GOOD, NOW, 0);
    expect(s.words.find((w) => w.lemma === 'a')!.card).toMatchObject({ state: 2, due: NOW + 2 * DAY });
    expect(isDue(s.words.find((w) => w.lemma === 'a')!, NOW)).toBe(false);
    expect(dueCount(s, NOW + 2 * DAY)).toBe(2);
    s = rateWord(s, 'b', AGAIN, NOW);
    expect(s.words.find((w) => w.lemma === 'b')!.card).toMatchObject({ state: 1, due: NOW + 600_000 });
    // Reviewing an already scheduled card continues its schedule.
    s = rateWord(s, 'b', GOOD, NOW + 600_000);
    expect(s.words.find((w) => w.lemma === 'b')!.card!.reps).toBe(2);
  });
});

describe('lists, progress, minutes', () => {
  it('toggles ids', () => {
    const s = toggleIn(emptyState(), 'follows', 'c');
    expect(s.follows).toEqual(['c']);
    expect(toggleIn(s, 'follows', 'c').follows).toEqual([]);
  });

  it('keeps progress and lists unfinished videos, newest first', () => {
    let s = emptyState();
    expect(saveProgress(s, 'a', 2, 100, NOW)).toBe(s);
    s = saveProgress(s, 'a', 10, 100, NOW);
    s = saveProgress(s, 'b', 50, 100, NOW + 1);
    s = saveProgress(s, 'c', 99, 100, NOW + 2);
    expect(continueWatching(s).map((x) => x.id)).toEqual(['b', 'a']);
    expect(isFinished({ t: 5, dur: 0, at: 0 })).toBe(false);
  });

  it('adds watched time and counts the streak', () => {
    let s = emptyState();
    expect(addWatched(s, 0, NOW)).toBe(s);
    expect(streak(s, NOW)).toBe(0);
    s = addWatched(s, 90, NOW - DAY);
    s = addWatched(s, 70, NOW - 2 * DAY);
    expect(streak(s, NOW)).toBe(2); // today not started yet
    s = addWatched(s, 30, NOW);
    s = addWatched(s, 30, NOW);
    expect(minutesToday(s, NOW)).toBe(1);
    expect(minutesToday(s, NOW + 5 * DAY)).toBe(0);
    expect(streak(s, NOW)).toBe(3);
  });

  it('settings and AI explains', () => {
    expect(setSettings(emptyState(), { rate: 0.75 }).settings.rate).toBe(0.75);
    let s = emptyState();
    for (let i = 0; i < FREE.aiExplains; i++) {
      const r = spendAiExplain(s);
      expect(r.ok).toBe(true);
      s = r.state;
    }
    expect(spendAiExplain(s)).toEqual({ state: s, ok: false });
  });

  it('counts dictation sentences per day, once each, and the day joins the streak', () => {
    let s = emptyState();
    expect([dictationUsed(s, NOW), dictationLeft(s, NOW)]).toEqual([0, FREE.dictationPerDay]);
    let r = completeDictation(s, 'v:1', NOW);
    expect(r.counted).toBe(true);
    s = r.state;
    r = completeDictation(s, 'v:2', NOW);
    s = r.state;
    r = completeDictation(s, 'v:1', NOW);
    expect(r.counted).toBe(false);
    s = r.state;
    expect(s.dictation.recent).toEqual(['v:2', 'v:1']);
    expect(dictationUsed(s, NOW)).toBe(2);
    expect(streak(s, NOW)).toBe(1);
    expect(s.practiced).toEqual([dayOf(NOW)]);
    // a new day: the count starts again
    const tomorrow = NOW + 86_400_000;
    expect(dictationUsed(s, tomorrow)).toBe(0);
    s = completeDictation(s, 'v:1', tomorrow).state;
    expect([dictationUsed(s, tomorrow), s.practiced.length]).toEqual([1, 2]);
    for (let i = 0; i < 6; i++) s = completeDictation(s, `w:${i}`, tomorrow).state;
    expect(dictationLeft(s, tomorrow)).toBe(0);
    // kept through storage, damaged values dropped
    expect(parseState(JSON.stringify(s)).dictation).toEqual(s.dictation);
    expect(parseState(JSON.stringify({ dictation: { keys: [1, 'a'] }, practiced: 'x' }))).toMatchObject({
      dictation: { day: '', keys: ['a'], recent: [] },
      practiced: [],
    });
  });
});
