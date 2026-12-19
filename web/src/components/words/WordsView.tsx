'use client';

import { Icon, Logo } from '@solotube/ui';
import Link from 'next/link';
import { useEffect, useMemo, useRef, useState } from 'react';
import { posLabel, useHref, useLocale, useT } from '@/i18n';
import { clock } from '@/lib/player/rules';
import { loadFullDict } from '@/lib/data/client';
import type { Library } from '@/lib/data/library';
import { useClock } from '@/lib/hooks/use-clock';
import { TOUCH, useMedia } from '@/lib/hooks/use-media';
import { FREE, removeWord, streak, toggleWord, type LearnerState, type SavedWord } from '@/lib/store/learner';
import { learnerStore, useLearner } from '@/lib/store/store';
import { headword, type Dict, type DictEntry } from '@/lib/words/dict';
import { memoryLevel } from '@/lib/words/fsrs';
import { Thumb } from '@/components/cards/Cards';
import { AppShell } from '@/components/shell/AppShell';
import { Dialog } from '@/components/ui/Dialog';
import { MenuChip } from '@/components/ui/Menu';
import { useToast } from '@/components/ui/Toast';
import { useAudio } from '@/components/watch/WordCard';
import { nextDue } from './review-logic';
import { counts, listWords, reviewMinutes, suggest, tagOf, type WordFilter, type WordSort } from './words-logic';
import x from './Words.module.css';

const FILTERS: readonly WordFilter[] = ['all', 'due', 'learning', 'mastered'];
const selectWords = (s: LearnerState) => s.words;

/** The whole dictionary, for meanings, pronunciation and "Add a word". */
export function useFullDict() {
  const [dict, setDict] = useState<Dict | null | 'failed'>(null);
  const [attempt, setAttempt] = useState(0);
  useEffect(() => {
    let live = true;
    loadFullDict().then(
      (d) => live && setDict(d),
      () => live && setDict('failed'),
    );
    return () => {
      live = false;
    };
  }, [attempt]);
  return { dict, retry: () => (setDict(null), setAttempt((n) => n + 1)) };
}

/** "Tomorrow at 9:30", "Dec 24 at 9:30": when the next review is. */
export function useWhen() {
  const t = useT();
  const tag = useLocale() === 'vi' ? 'vi-VN' : 'en-US';
  return (ms: number, now: number) => {
    const d = new Date(ms);
    const time = new Intl.DateTimeFormat(tag, { hour: 'numeric', minute: '2-digit' }).format(d);
    const dayDiff = Math.round((new Date(d).setHours(0, 0, 0, 0) - new Date(now).setHours(0, 0, 0, 0)) / 86_400_000);
    if (dayDiff <= 0) return t.words.todayAt(time);
    if (dayDiff === 1) return t.words.tomorrowAt(time);
    return new Intl.DateTimeFormat(tag, { month: 'short', day: 'numeric' }).format(d);
  };
}

function Bars({ level, label }: { level: number; label: string }) {
  return (
    <div className={x.str} role="img" aria-label={label}>
      {[1, 2, 3, 4, 5].map((i) => (
        <i key={i} className={i <= level ? x.f : ''} />
      ))}
    </div>
  );
}

/** The Words page: flashcard review, stats, and the saved words with where each was heard. */
export function WordsView({ library }: { library: Library }) {
  const t = useT();
  const href = useHref();
  const toast = useToast();
  const phone = useMedia('(max-width: 699px)');
  const touch = useMedia(TOUCH);
  const words = useLearner(selectWords);
  const minutes = useLearner((s) => s.minutes);
  const practiced = useLearner((s) => s.practiced);
  const now = useClock();
  const when = useWhen();
  const { dict, retry } = useFullDict();
  const d = dict === 'failed' ? null : dict;
  const { playing, play } = useAudio();
  const [filter, setFilter] = useState<WordFilter>('all');
  const [sort, setSort] = useState<WordSort>('recent');
  const [query, setQuery] = useState('');
  const [adding, setAdding] = useState(false);
  const [menu, setMenu] = useState<string | null>(null);

  // A click outside the open "more" menu closes it.
  useEffect(() => {
    if (!menu) return;
    const onDown = (e: PointerEvent) => {
      if (!(e.target as Element).closest?.(`[data-more="${CSS.escape(menu)}"]`)) setMenu(null);
    };
    document.addEventListener('pointerdown', onDown);
    return () => document.removeEventListener('pointerdown', onDown);
  }, [menu]);

  const c = useMemo(() => counts(words, now), [words, now]);
  const list = useMemo(() => listWords(words, { filter, query, sort, now, dict: d }), [words, filter, query, sort, now, d]);
  const videos = useMemo(() => new Map(library.videos.map((v) => [v.id, v])), [library.videos]);
  const videoCount = new Set(words.map((w) => w.videoId).filter((id) => id)).size;
  const days = streak({ minutes, practiced }, now);
  const upcoming = nextDue(words);
  const preview = words.find((w) => tagOf(w, now) !== null) ?? words[0];

  const remove = (w: SavedWord) => {
    setMenu(null);
    learnerStore().update((s) => removeWord(s, w.lemma));
    toast({
      text: t.words.removed(w.lemma),
      icon: 'trash',
      action: { label: t.words.undo, run: () => learnerStore().update((s) => ({ ...s, words: [w, ...s.words] })) },
    });
  };

  const entry = (w: SavedWord): DictEntry | undefined => d?.entries[w.lemma];

  const source = (w: SavedWord) => {
    const v = videos.get(w.videoId);
    if (!v) return <span className="cap">{t.words.addedByHand}</span>;
    return (
      <Link href={`${href(`/watch/${v.id}`)}?t=${Math.floor(w.t)}`} className={x.src}>
        <div className={x.srcThumb}>
          <Thumb videoId={v.id} />
        </div>
        <div className="grow" style={{ minWidth: 0 }}>
          <div className={`clamp1 ${x.srcTitle}`}>{v.title}</div>
          <div className="cap clamp1">
            {v.channel.title} · {clock(w.t)}
          </div>
        </div>
      </Link>
    );
  };

  const moreMenu = (w: SavedWord) => (
    <div className={x.moreBox} data-more={w.lemma}>
      <button
        type="button"
        className="ibtn"
        aria-label={t.words.more(w.lemma)}
        aria-haspopup="menu"
        aria-expanded={menu === w.lemma}
        onClick={() => setMenu(menu === w.lemma ? null : w.lemma)}
      >
        <Icon name="more" size={20} />
      </button>
      {menu === w.lemma && (
        <div className={`menuList ${x.menu}`} role="menu" onKeyDown={(e) => e.key === 'Escape' && setMenu(null)}>
          {videos.has(w.videoId) && (
            <Link role="menuitem" href={`${href(`/watch/${w.videoId}`)}?t=${Math.floor(w.t)}`}>
              <Icon name="play" size={18} />
              {t.words.watchMoment}
            </Link>
          )}
          <button type="button" role="menuitem" onClick={() => remove(w)}>
            <Icon name="trash" size={18} />
            {t.words.remove}
          </button>
        </div>
      )}
    </div>
  );

  const tag = (w: SavedWord) => {
    const k = tagOf(w, now);
    return k && <span className={`lvl ${k === 'new' ? x.newTag : ''}`}>{t.words.tags[k]}</span>;
  };

  const speaker = (w: SavedWord) => {
    const e = entry(w);
    const url = e?.audio.us || e?.audio.uk;
    return (
      <button
        type="button"
        className={`ibtn tonal ${x.speak} ${playing && playing === url ? 'audOn' : ''}`}
        aria-label={t.words.play(w.lemma)}
        onClick={() => play(url!)}
        disabled={!url}
      >
        <Icon name="speaker" size={phone ? 17 : 16} />
      </button>
    );
  };

  // ---------- empty ----------

  if (words.length === 0) {
    return (
      <AppShell active="words" channels={library.channels}>
        <div className={x.page}>
          <h1 className="h1">{t.words.title}</h1>
          <div className="muted" style={{ marginTop: 4 }}>
            {t.words.emptySubtitle}
          </div>
          <div className={`card ${x.emptyCard}`}>
            <div className="state">
              <Logo size={72} />
              <div className="t">{t.words.emptyTitle}</div>
              <div className="d">{touch ? t.words.emptyBodyTouch : t.words.emptyBody}</div>
              <div className={x.demo} aria-hidden="true">
                <div>
                  <span className={x.demoEn}>
                    {t.words.emptyDemoEn} <span className={x.demoOn}>{t.words.emptyDemoWord}</span> {t.words.emptyDemoEnEnd}
                  </span>
                </div>
                <div className={x.demoVi}>{t.words.emptyDemoVi}</div>
              </div>
              <div className="row" style={{ gap: 8, marginTop: 28, flexWrap: 'wrap', justifyContent: 'center' }}>
                <Link href={href('/')} className="btn primary lg">
                  <Icon name="home" size={18} />
                  {t.words.findVideo}
                </Link>
                <button type="button" className="btn ghost lg" onClick={() => setAdding(true)}>
                  <Icon name="plus" size={18} />
                  {t.words.add}
                </button>
              </div>
            </div>
          </div>
        </div>
        {adding && <AddWord dict={dict} retry={retry} onClose={() => setAdding(false)} />}
      </AppShell>
    );
  }

  // ---------- list ----------

  const hero = (
    <div className={`card ${x.hero}`}>
      {!phone && (
        <div className={x.fcard} aria-hidden="true">
          <div className={x.c} style={{ transform: 'rotate(-6deg) translate(-8px,6px)', opacity: 0.5 }} />
          <div className={x.c} style={{ transform: 'rotate(3deg)', opacity: 0.75 }} />
          <div className={`${x.c} ${x.front}`}>
            <div className={x.fw}>{headword(preview!.lemma, d?.entries[preview!.lemma])}</div>
            <div className="cap">{d?.entries[preview!.lemma]?.ipaUs}</div>
            <div className={x.flipHint}>
              <Icon name="speaker" size={13} />
              {touch ? t.words.flipTouch : t.words.flip}
            </div>
          </div>
        </div>
      )}
      <div className="grow">
        <div className="over" style={{ color: 'var(--gt)' }}>
          {t.words.flashcards}
        </div>
        <div className={x.heroT}>{c.due > 0 ? (phone ? t.words.dueShort(c.due) : t.words.dueToday(c.due)) : t.words.allDone}</div>
        <div className="muted" style={{ marginTop: 4 }}>
          {/* Nothing due means every word has been reviewed, so one is scheduled. */}
          {c.due > 0 ? t.words.dueNote(reviewMinutes(c.due)) : t.words.nextAt(when(upcoming!, now))}
        </div>
        <div className={x.heroBtns}>
          {c.due > 0 && (
            <Link href={href('/words/review')} className={`btn primary ${phone ? 'grow' : 'lg'}`}>
              <Icon name="cards" size={phone ? 17 : 19} />
              {t.words.startReview}
            </Link>
          )}
          <Link href={href('/words/dictation')} className={`btn ${phone ? `tonal ${x.dictM}` : 'ghost lg'}`}>
            <Icon name="headphones" size={phone ? 17 : 19} />
            {t.words.dictation}
          </Link>
        </div>
      </div>
    </div>
  );

  const left = Math.max(0, FREE.savedWords - words.length);
  const stats = (
    <div className={`card ${x.stats}`}>
      <div className={x.kpis}>
        {(
          [
            [c.learning, t.words.learning],
            [c.mastered, t.words.mastered],
            [days, t.words.streak],
          ] as const
        ).map(([n, l]) => (
          <div key={l} className={x.kpi}>
            <div className={x.kn}>{n}</div>
            <div className="cap">{l}</div>
          </div>
        ))}
      </div>
      <div className="divider" />
      <div>
        <div className="row cap" style={{ justifyContent: 'space-between' }}>
          <span style={{ color: 'var(--t1)', fontWeight: 600 }}>{t.words.freeUsed(words.length, FREE.savedWords)}</span>
          <span>{t.words.freeLeft(left)}</span>
        </div>
        <div className={x.meter} aria-hidden="true">
          <i className={x.f} style={{ flex: words.length }} />
          <i style={{ flex: left }} />
        </div>
      </div>
      <div className="cap" style={{ fontSize: 13, lineHeight: '18px' }}>
        {t.words.premiumNote}
      </div>
    </div>
  );

  const toolbar = (
    <div className={x.toolbar}>
      <label className={x.search}>
        <Icon name="search" size={17} />
        <input
          className="noring"
          type="search"
          value={query}
          onChange={(e) => setQuery(e.target.value)}
          placeholder={t.words.searchLabel}
          aria-label={t.words.searchLabel}
        />
      </label>
      <div className={x.chips} role="group" aria-label={t.words.filterLabel}>
        {FILTERS.map((f) => (
          <button key={f} type="button" className="chip" aria-pressed={filter === f} onClick={() => setFilter(f)}>
            {t.words.filters[f]} <span style={{ opacity: 0.6 }}>{c[f]}</span>
          </button>
        ))}
      </div>
      <span className="grow" />
      <MenuChip
        label={t.words.sorts[sort]}
        value={sort}
        options={(['recent', 'az', 'memory'] as const).map((v) => ({ value: v, label: t.words.sorts[v] }))}
        onChange={setSort}
      />
    </div>
  );

  const failed = dict === 'failed' && (
    <div className={`${x.alert}`} role="alert">
      {t.words.loadFailed}
      <button type="button" className="btn tonal sm" onClick={retry}>
        <Icon name="refresh" size={15} />
        {t.common.retry}
      </button>
    </div>
  );

  const table = (
    <table className={x.wt}>
      <thead>
        <tr>
          <th style={{ width: 200 }}>{t.words.cols.word}</th>
          <th style={{ width: 190 }}>{t.words.cols.pron}</th>
          <th>{t.words.cols.meaning}</th>
          <th className={x.colFrom}>{t.words.cols.from}</th>
          <th style={{ width: 96 }}>{t.words.cols.memory}</th>
          <th style={{ width: 56 }} />
        </tr>
      </thead>
      <tbody>
        {list.map((w) => {
          const e = entry(w);
          const level = memoryLevel(w.card);
          return (
            <tr key={w.lemma}>
              <td>
                <div className="row" style={{ gap: 8 }}>
                  <span className={x.word} lang="en">
                    {headword(w.lemma, e)}
                  </span>
                  {tag(w)}
                </div>
                <div className="cap">{e ? posLabel(t.words.pos, e.pos) : ''}</div>
              </td>
              <td>
                <div className="row" style={{ gap: 8 }}>
                  {speaker(w)}
                  <span className="muted">{e?.ipaUs}</span>
                </div>
              </td>
              <td className="vi" lang="vi" style={{ fontSize: 15 }}>
                {e ? e.meaning : d ? '' : <span className="sk" style={{ display: 'block', height: 14, width: '60%' }} />}
              </td>
              <td className={x.colFrom}>{source(w)}</td>
              <td>
                <Bars level={level} label={t.words.memory(level)} />
              </td>
              <td>{moreMenu(w)}</td>
            </tr>
          );
        })}
      </tbody>
    </table>
  );

  const mobileList = (
    <div className={x.mlist}>
      {list.map((w) => {
        const e = entry(w);
        const level = memoryLevel(w.card);
        const v = videos.get(w.videoId);
        const text = (
          <>
            <div className={x.mhead}>
              <span className={x.word} lang="en">
                {headword(w.lemma, e)}
              </span>
              <span className="cap">{e?.ipaUs}</span>
              {tag(w)}
            </div>
            <div className="vi" lang="vi" style={{ fontSize: 14, marginTop: 2 }}>
              {e?.meaning}
            </div>
            <div className="cap clamp1" style={{ marginTop: 2 }}>
              {v ? `${v.title.split(' | ')[0]} · ${clock(w.t)}` : t.words.addedByHand}
            </div>
          </>
        );
        return (
          <div key={w.lemma} className={x.mrow}>
            {/* Tapping a word opens the moment it was saved from. */}
            {v ? (
              <Link href={`${href(`/watch/${v.id}`)}?t=${Math.floor(w.t)}`} className={`grow ${x.mtext}`}>
                {text}
              </Link>
            ) : (
              <div className={`grow ${x.mtext}`}>{text}</div>
            )}
            <Bars level={level} label={t.words.memory(level)} />
            {speaker(w)}
            {moreMenu(w)}
          </div>
        );
      })}
    </div>
  );

  return (
    <AppShell active="words" channels={library.channels}>
      <div className={x.page}>
        <div className={x.head}>
          <div className="grow">
            <h1 className="h1">{t.words.title}</h1>
            <div className="muted" style={{ marginTop: 4 }}>
              {t.words.subtitle(words.length, videoCount)}
            </div>
          </div>
          <Link href={href('/premium')} className={`btn tonal ${x.hideM}`} title={t.words.exportNote}>
            <Icon name="lock" size={16} />
            {t.words.exportPdf}
          </Link>
          <button type="button" className={phone ? 'ibtn' : 'btn tonal'} aria-label={t.words.add} onClick={() => setAdding(true)}>
            <Icon name="plus" size={phone ? 22 : 17} />
            {!phone && t.words.add}
          </button>
        </div>
        <div className={x.top}>
          {hero}
          {stats}
        </div>
        {failed}
        {toolbar}
        {list.length === 0 ? <div className={x.none}>{t.words.noMatch}</div> : phone ? mobileList : table}
      </div>
      {adding && <AddWord dict={dict} retry={retry} onClose={() => setAdding(false)} />}
    </AppShell>
  );
}

/** Saves a word typed in "Add a word" (it has no video or sentence). */
function saveByHand(e: DictEntry) {
  const { state, result } = toggleWord(learnerStore().get(), { lemma: e.lemma, word: e.lemma, videoId: '', t: 0, en: '', vi: '' }, Date.now());
  learnerStore().update(() => state);
  return result;
}

/** "Add a word": look a word up in the dictionary and save it without a video. */
function AddWord({ dict, retry, onClose }: { dict: Dict | null | 'failed'; retry: () => void; onClose: () => void }) {
  const t = useT();
  const toast = useToast();
  const [typed, setTyped] = useState('');
  const saved = useLearner(selectWords);
  const input = useRef<HTMLInputElement>(null);
  const d = dict === 'failed' ? null : dict;
  const hits = d ? suggest(d, typed) : [];
  const add = (e: DictEntry) => {
    const result = saveByHand(e);
    toast(result === 'full' ? { text: t.word.fullTitle, icon: 'bookmark' } : { text: t.word.savedToast(e.lemma), icon: 'bookmarkFill' });
    setTyped('');
    input.current?.focus();
  };
  return (
    <Dialog label={t.words.addTitle} onClose={onClose} sheetOnPhone>
      <div className="row">
        <h2 className="grow" style={{ fontSize: 20, fontWeight: 700 }}>
          {t.words.addTitle}
        </h2>
        <button type="button" className="ibtn" aria-label={t.common.closeEsc} onClick={onClose} style={{ marginRight: -8, color: 'var(--t2)' }}>
          <Icon name="x" size={20} />
        </button>
      </div>
      <label className={x.addField}>
        <Icon name="search" size={18} />
        <input
          className="noring"
          ref={input}
          data-autofocus
          value={typed}
          onChange={(e) => setTyped(e.target.value)}
          placeholder={t.words.addPlaceholder}
          aria-label={t.words.addPlaceholder}
          autoComplete="off"
          autoCapitalize="none"
          spellCheck={false}
        />
      </label>
      {dict === 'failed' && (
        <div className={x.alert} role="alert">
          {t.words.loadFailed}
          <button type="button" className="btn tonal sm" onClick={retry}>
            {t.common.retry}
          </button>
        </div>
      )}
      {dict === null && typed && <div className="sk" style={{ height: 48, marginTop: 12 }} />}
      {d && typed.trim() && hits.length === 0 && <div className={x.none}>{t.words.addNone}</div>}
      <div className={x.hits}>
        {hits.map((e) => {
          const on = saved.some((w) => w.lemma === e.lemma);
          return (
            <div key={e.lemma} className={x.hit}>
              <div className="grow" style={{ minWidth: 0 }}>
                <div>
                  <b lang="en">{headword(e.lemma, e)}</b> <span className="cap">{e.ipaUs}</span>
                </div>
                <div className="vi clamp1" lang="vi" style={{ fontSize: 14 }}>
                  {e.meaning}
                </div>
              </div>
              {on ? (
                <span className={`cap ${x.savedNote}`}>
                  <Icon name="check" size={15} />
                  {t.words.addSaved}
                </span>
              ) : (
                <button type="button" className="btn tonal sm" onClick={() => add(e)} aria-label={`${t.word.save}: ${e.lemma}`}>
                  <Icon name="bookmark" size={15} />
                  {t.word.save}
                </button>
              )}
            </div>
          );
        })}
      </div>
    </Dialog>
  );
}
