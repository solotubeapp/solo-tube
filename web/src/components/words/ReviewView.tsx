'use client';

import { Icon } from '@solotube/ui';
import Link from 'next/link';
import { useEffect, useEffectEvent, useMemo, useState, useSyncExternalStore } from 'react';
import { posLabel, useHref, useT } from '@/i18n';
import type { Library } from '@/lib/data/library';
import { useClock } from '@/lib/hooks/use-clock';
import { clock } from '@/lib/player/rules';
import { rateWord, type LearnerState, type SavedWord } from '@/lib/store/learner';
import { learnerStore, noSubscribe, useLearner } from '@/lib/store/store';
import { headword, type Dict } from '@/lib/words/dict';
import { AGAIN, GOOD } from '@/lib/words/fsrs';
import { curly, normalizeWord, tokenize } from '@/lib/words/tokenize';
import { AppShell } from '@/components/shell/AppShell';
import { useAudio } from '@/components/watch/WordCard';
import { answer, nextDue, skipMissing, startReview, type ReviewSession } from './review-logic';
import { useFullDict, useWhen } from './WordsView';
import r from './Review.module.css';

const selectWords = (s: LearnerState) => s.words;
const onClient = () => true;
const onServer = () => false;

/** The saved sentence with the word marked. */
function Sentence({ w }: { w: SavedWord }) {
  const forms = new Set([normalizeWord(w.word), w.lemma]);
  const tokens = tokenize(curly(w.en));
  return (
    <>
      {tokens.map((tk, i) => {
        const sep = i < tokens.length - 1 ? ' ' : '';
        return forms.has(normalizeWord(tk.word)) ? (
          <span key={i}>
            <mark className={r.mark}>{tk.text}</mark>
            {sep}
          </span>
        ) : (
          tk.text + sep
        );
      })}
    </>
  );
}

/** Flashcards: the words due, one at a time; "Got it" or "Study again" schedules each with FSRS. */
export function ReviewView({ library }: { library: Library }) {
  // The queue is built from this browser's words, so the session starts after hydration.
  const ready = useSyncExternalStore(noSubscribe, onClient, onServer);
  const { dict } = useFullDict();
  return (
    <AppShell active="words" channels={library.channels}>
      {ready ? <Session library={library} dict={dict === 'failed' ? null : dict} /> : <div className={r.page} />}
    </AppShell>
  );
}

function Session({ library, dict }: { library: Library; dict: Dict | null }) {
  const t = useT();
  const href = useHref();
  const when = useWhen();
  const now = useClock();
  const words = useLearner(selectWords);
  const [session, setSession] = useState<ReviewSession>(() => startReview(learnerStore().get().words, Date.now()));
  const [flipped, setFlipped] = useState(false);
  const { playing, play } = useAudio();
  const saved = useMemo(() => new Set(words.map((w) => w.lemma)), [words]);
  const live = skipMissing(session, saved);
  const lemma = live.queue[0];
  const word = words.find((w) => w.lemma === lemma);
  const entry = word && dict?.entries[word.lemma];
  const audio = entry ? entry.audio.us || entry.audio.uk : '';
  const video = word && library.videos.find((v) => v.id === word.videoId);

  const flip = () => {
    setFlipped(true);
    if (audio) play(audio);
  };
  const rate = (ok: boolean) => {
    learnerStore().update((s) => rateWord(s, lemma!, ok ? GOOD : AGAIN, Date.now()));
    setSession(answer(live, ok));
    setFlipped(false);
  };

  const onKey = useEffectEvent((e: KeyboardEvent) => {
    if (e.ctrlKey || e.metaKey || e.altKey || !word) return;
    const press = e.key === ' ' || e.key === 'Enter';
    // Space and Enter on a focused button or link press it.
    if (press && (e.target as Element).closest?.('a, button')) return;
    if (!flipped && press) flip();
    else if (flipped && e.key === '1') rate(false);
    else if (flipped && e.key === '2') rate(true);
    else return;
    e.preventDefault();
  });
  useEffect(() => {
    const on = (e: KeyboardEvent) => onKey(e);
    window.addEventListener('keydown', on);
    return () => window.removeEventListener('keydown', on);
  }, []);

  if (session.total === 0 || !word) {
    const none = session.total === 0;
    const next = nextDue(words);
    return (
      <div className={r.page}>
        <div className={`card ${r.done}`}>
          <span className={r.doneIc}>
            <Icon name={none ? 'cards' : 'check'} size={32} />
          </span>
          <h1 className={r.doneT}>{none ? t.review.noneTitle : t.review.doneTitle}</h1>
          <div className="muted">{none ? t.review.noneBody : t.review.doneBody(session.gotIt, session.again)}</div>
          {next !== null && <div className="cap">{t.review.next(when(next, now))}</div>}
          <div className="row" style={{ gap: 8, marginTop: 16, flexWrap: 'wrap', justifyContent: 'center' }}>
            <Link href={href('/words')} className="btn primary lg">
              {t.review.back}
            </Link>
            <Link href={href('/words/dictation')} className="btn ghost lg">
              <Icon name="headphones" size={18} />
              {t.words.dictation}
            </Link>
          </div>
        </div>
      </div>
    );
  }

  const n = session.total;
  // Every answer moves the counter on; a card studied again comes back as one more card.
  const i = session.gotIt + session.again + 1;
  const shown = n + session.again;
  return (
    <div className={r.page}>
      <div className={r.top}>
        <Link href={href('/words')} className="ibtn" aria-label={t.review.close} title={t.review.close}>
          <Icon name="x" size={22} />
        </Link>
        <div className={r.bar} role="progressbar" aria-label={t.review.progress(i, shown)} aria-valuemin={0} aria-valuemax={n} aria-valuenow={session.gotIt}>
          <i style={{ width: `${(session.gotIt / n) * 100}%` }} />
        </div>
        <span className="cap">{t.review.progress(i, shown)}</span>
      </div>

      <div className={`card ${r.card}`} aria-live="polite">
        <div className={r.word} lang="en">
          {headword(word.lemma, entry)}
        </div>
        <div className="row" style={{ gap: 8, justifyContent: 'center' }}>
          {entry?.ipaUs && <span className="muted">{entry.ipaUs}</span>}
          {audio && (
            <button
              type="button"
              className={`ibtn tonal ${r.speak} ${playing === audio ? 'audOn' : ''}`}
              aria-label={t.words.play(word.lemma)}
              onClick={() => play(audio)}
            >
              <Icon name="speaker" size={18} />
            </button>
          )}
        </div>
        {flipped ? (
          <div className={r.back}>
            {entry && (
              <>
                <div className="cap">{posLabel(t.words.pos, entry.pos)}</div>
                <div className={r.meaning} lang="vi">
                  {entry.meaning}
                </div>
                {entry.definition && (
                  <div className="muted" style={{ marginTop: 4 }}>
                    {entry.definition}
                  </div>
                )}
              </>
            )}
            {word.en && (
              <div className={r.heard}>
                <div className="over">{t.review.heard}</div>
                <div className={r.en} lang="en">
                  <Sentence w={word} />
                </div>
                {word.vi && (
                  <div className="vi" lang="vi">
                    {word.vi}
                  </div>
                )}
                {video && (
                  <Link href={`${href(`/watch/${video.id}`)}?t=${Math.floor(word.t)}`} className={r.watch}>
                    <Icon name="play" size={15} />
                    {t.review.watch} · {video.title.split(' | ')[0]} · {clock(word.t)}
                  </Link>
                )}
              </div>
            )}
          </div>
        ) : (
          <button type="button" className={`btn primary lg ${r.show}`} onClick={flip}>
            {t.review.show}
          </button>
        )}
      </div>

      {flipped && (
        <div className={r.answers}>
          <button type="button" className={`btn tonal lg ${r.again}`} onClick={() => rate(false)}>
            <Icon name="refresh" size={18} />
            {t.review.again}
            <kbd className="pt-mouse">1</kbd>
          </button>
          <button type="button" className={`btn primary lg ${r.got}`} onClick={() => rate(true)}>
            <Icon name="check" size={18} />
            {t.review.gotIt}
            <kbd className="pt-mouse">2</kbd>
          </button>
        </div>
      )}
      <div className={`cap pt-mouse ${r.keys}`}>{t.review.keys}</div>
    </div>
  );
}
