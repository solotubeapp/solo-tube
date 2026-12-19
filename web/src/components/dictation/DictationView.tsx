'use client';

import { Icon } from '@solotube/ui';
import Link from 'next/link';
import { useRouter } from 'next/navigation';
import { Fragment, useEffect, useMemo, useRef, useState, useSyncExternalStore, type ReactNode } from 'react';
import { posLabel, useHref, useLocale, useT } from '@/i18n';
import type { Messages } from '@/i18n/en';
import { loadCues } from '@/lib/data/client';
import type { Library } from '@/lib/data/library';
import { useClock } from '@/lib/hooks/use-clock';
import { checkDictation, dictationHint, type DictationResult, type DictationToken } from '@/lib/dictation/checker';
import { daySeed, itemKey, orderDictation, sentenceAt, sentencesFromCues, type DictationItem } from '@/lib/dictation/items';
import { SegmentAudio, type SegmentSnapshot, type SegmentYt } from '@/lib/dictation/segment';
import { loadYouTubeApi, playerVars } from '@/lib/player/youtube';
import { landingPage } from '@/lib/public';
import { completeDictation, dayOf, dictationLeft, dictationUsed, dueCount, FREE, isSaved, toggleWord, type LearnerState } from '@/lib/store/learner';
import { learnerStore, noSubscribe, useLearner } from '@/lib/store/store';
import { AppShell } from '@/components/shell/AppShell';
import { Dialog } from '@/components/ui/Dialog';
import { useToast } from '@/components/ui/Toast';
import { useFullDict } from '@/components/words/WordsView';
import { isGood, missedWord, savedMoments, shortMeaning, showCounter, sourcesFor, type ItemsState } from './dictation-logic';
import d from './Dictation.module.css';
import { headword } from '@/lib/words/dict';

const onClient = () => true;
const onServer = () => false;
const selectDictation = (s: LearnerState) => s.dictation;
const selectWords = (s: LearnerState) => s.words;
const selectAll = (s: LearnerState) => s;
const IDLE: SegmentSnapshot = { ready: false, playing: false, failed: false, slow: false };

/** Dictation: listen to a sentence from a video, type it, see what was right. */
export function DictationView({ library }: { library: Library }) {
  // Sentences come from this browser's words and history, so the page starts after hydration.
  const ready = useSyncExternalStore(noSubscribe, onClient, onServer);
  return (
    <AppShell active="words" channels={library.channels}>
      {ready ? <Loader library={library} /> : <div className={d.page} />}
    </AppShell>
  );
}

/** Builds today's sentences once per visit: from saved words, watched videos, then the library. */
async function buildItems(library: Library): Promise<ItemsState> {
  const s = learnerStore().get();
  const ids = sourcesFor(s, library);
  const subs = await Promise.all(ids.map((id) => loadCues(id).catch(() => null)));
  if (ids.length > 0 && subs.every((c) => c === null)) return { status: 'failed' };
  const saved: DictationItem[] = [];
  const others: DictationItem[] = [];
  ids.forEach((id, i) => {
    const cues = subs[i];
    if (!cues?.length) return;
    const title = library.videos.find((v) => v.id === id)!.title.split(' | ')[0]!;
    for (const at of savedMoments(s, id)) {
      const it = sentenceAt(id, title, cues, at);
      if (it) saved.push(it);
    }
    others.push(...sentencesFromCues(id, title, cues));
  });
  const items = orderDictation({ saved, others, recent: new Set(s.dictation.recent), seed: daySeed(dayOf(Date.now())) });
  return { status: 'ready', items };
}

function Loader({ library }: { library: Library }) {
  const t = useT();
  const href = useHref();
  const [state, setState] = useState<ItemsState>({ status: 'loading' });
  const [attempt, setAttempt] = useState(0);
  useEffect(() => {
    let live = true;
    buildItems(library).then((s) => live && setState(s));
    return () => {
      live = false;
    };
  }, [library, attempt]);

  if (state.status === 'loading') {
    return (
      <div className={d.page}>
        <Header />
        <div className={`sk ${d.skel}`} role="status" aria-label={t.common.loading} />
      </div>
    );
  }
  if (state.status === 'failed') {
    return (
      <Message icon="wifiOff" title={t.dictation.loadFailed} body={t.dictation.loadFailedBody}>
        <button
          type="button"
          className="btn primary lg"
          onClick={() => {
            setState({ status: 'loading' });
            setAttempt((n) => n + 1);
          }}
        >
          {t.common.retry}
        </button>
      </Message>
    );
  }
  if (state.items.length === 0) {
    return (
      <Message icon="headphones" title={t.dictation.emptyTitle} body={t.dictation.emptyBody}>
        <Link href={href('/')} className="btn primary lg">
          {t.dictation.findVideo}
        </Link>
      </Message>
    );
  }
  return <Session items={state.items} />;
}

/** The title row: close, "Dictation" and, near the Free limit, the counter. */
function Header({ onClose, onCounter }: { onClose?: () => void; onCounter?: () => void }) {
  const t = useT();
  const href = useHref();
  const dict = useLearner(selectDictation);
  const left = dictationLeft({ dictation: dict }, useClock());
  return (
    <div className={d.top}>
      {onClose ? (
        <button type="button" className="ibtn" aria-label={t.dictation.close} title={t.dictation.close} onClick={onClose}>
          <Icon name="x" size={22} />
        </button>
      ) : (
        <Link href={href('/words')} className="ibtn" aria-label={t.dictation.close} title={t.dictation.close}>
          <Icon name="x" size={22} />
        </Link>
      )}
      <h1 className={d.title}>{t.dictation.title}</h1>
      {showCounter(left, FREE.dictationPerDay) && (
        <button type="button" className={d.counter} onClick={onCounter}>
          {t.dictation.counter(left)}
        </button>
      )}
    </div>
  );
}

function Message({ icon, title, body, children }: { icon: 'wifiOff' | 'headphones' | 'check'; title: string; body: string; children: ReactNode }) {
  return (
    <div className={d.page}>
      <Header />
      <div className={`card ${d.msg}`}>
        <span className={d.msgIc}>
          <Icon name={icon} size={30} />
        </span>
        <h2 className={d.msgT}>{title}</h2>
        <div className="muted">{body}</div>
        <div style={{ marginTop: 16 }}>{children}</div>
      </div>
    </div>
  );
}

/**
 * One hidden YouTube player that plays every sentence (see SegmentAudio). `failed` is
 * set when YouTube's script can't load.
 */
function useSegmentAudio(first: DictationItem) {
  const host = useRef<HTMLDivElement>(null);
  const firstRef = useRef(first);
  const [audio, setAudio] = useState<SegmentAudio | null>(null);
  const [failed, setFailed] = useState(false);
  useEffect(() => {
    const item = firstRef.current;
    const a = new SegmentAudio(item.videoId);
    a.prepare(item);
    setAudio(a);
    const box = host.current!;
    let cancelled = false;
    loadYouTubeApi().then(
      (YT) => {
        if (cancelled) return;
        const el = document.createElement('div');
        box.appendChild(el);
        new YT.Player(el, {
          videoId: item.videoId,
          width: '100%',
          height: '100%',
          playerVars: playerVars(Math.floor(Math.max(0, item.start - 0.15)), window.location.origin),
          events: {
            onReady: (e) => (cancelled ? e.target.destroy() : a.attach(e.target as SegmentYt)),
            onStateChange: (e) => a.onState(e.data),
            onError: () => a.onError(),
          },
        });
      },
      () => !cancelled && setFailed(true),
    );
    return () => {
      cancelled = true;
      a.dispose();
      box.replaceChildren();
    };
  }, []);
  // Client-only (the session starts after hydration): no server snapshot is needed.
  const snap = useSyncExternalStore(audio?.subscribe ?? noSubscribe, () => audio?.get() ?? IDLE);
  return { host, audio, snap, failed };
}

type LimitChoice = 'tomorrow' | 'dismiss';

function Session({ items }: { items: DictationItem[] }) {
  const t = useT();
  const href = useHref();
  const router = useRouter();
  const toast = useToast();
  const { dict } = useFullDict();
  const words = useLearner(selectWords);
  const { host, audio, snap, failed: playerFailed } = useSegmentAudio(items[0]!);
  const [index, setIndex] = useState(0);
  const [text, setText] = useState('');
  const [result, setResult] = useState<DictationResult | null>(null);
  const [hint, setHint] = useState(false);
  const [limit, setLimit] = useState(() => dictationLeft(learnerStore().get(), Date.now()) === 0);
  const [leaving, setLeaving] = useState(false);
  const next = useRef<HTMLButtonElement>(null);
  const item = items[index];
  const missed = useMemo(() => (result ? missedWord(dict === 'failed' ? null : dict, result) : null), [dict, result]);

  // After a check, focus moves to Next, so Enter goes on to the next sentence.
  useEffect(() => {
    if (result) next.current?.focus();
  }, [result]);

  const close = () => router.push(href('/words'));
  const unchecked = text.trim() !== '' && !result;
  const leave = () => (unchecked ? setLeaving(true) : close());

  const closeLimit = (choice: LimitChoice) => {
    setLimit(false);
    // "Come back tomorrow" leaves; dismissing leaves too, unless a checked sentence is still on screen to read.
    if (choice === 'tomorrow' || !result) close();
  };

  const check = () => {
    if (!item || text.trim() === '' || result) return;
    const r = checkDictation(item.en, text);
    audio?.stop();
    setResult(r);
    learnerStore().update((s) => completeDictation(s, itemKey(item), Date.now()).state);
  };

  const goNext = () => {
    if (dictationLeft(learnerStore().get(), Date.now()) === 0) return setLimit(true);
    const i = index + 1;
    setIndex(i);
    setResult(null);
    setHint(false);
    setText('');
    const it = items[i];
    if (it && audio) {
      audio.prepare(it);
      // The click on Next is the user gesture: the new sentence plays straight away.
      audio.play();
    }
  };

  const save = () => {
    // Only offered with a missed word on screen.
    const { entry, word } = missed!;
    const it = item!;
    let r = '';
    learnerStore().update((s) => {
      const x = toggleWord(s, { lemma: entry.lemma, word, videoId: it.videoId, t: it.start, en: it.en, vi: it.vi }, Date.now());
      r = x.result;
      return x.state;
    });
    if (r === 'full') toast({ text: t.dictation.wordsFull, icon: 'bookmark' });
  };

  if (!item) {
    return (
      <Message icon="check" title={t.dictation.doneTitle} body={t.dictation.doneBody}>
        <Link href={href('/words')} className="btn primary lg">
          {t.dictation.done}
        </Link>
      </Message>
    );
  }

  const saved = missed ? isSaved({ words } as LearnerState, missed.entry.lemma) : false;
  return (
    <div className={d.page}>
      <Header onClose={leave} onCounter={() => setLimit(true)} />
      <p className="muted" style={{ marginTop: 12 }}>
        {t.dictation.intro}
      </p>

      <div className={d.audio}>
        {/* The video plays hidden behind the card: its sound is the sentence. */}
        <div className={d.yt} ref={host} aria-hidden="true" inert />
        <div className={`card ${d.face}`}>
          <button
            type="button"
            className={`${d.play} ${snap.playing ? d.on : ''}`}
            aria-label={snap.playing ? t.dictation.stop : t.dictation.play}
            disabled={!snap.ready || snap.failed}
            onClick={() => (snap.playing ? audio!.stop() : audio!.play())}
          >
            <Icon name={snap.playing ? 'volume' : 'speaker'} size={34} />
          </button>
          <div className={d.chips}>
            <button type="button" className="chip" aria-pressed={snap.slow} aria-label={t.dictation.slow} onClick={() => audio?.setSlow(!snap.slow)}>
              <b>0.75x</b>
            </button>
            <button type="button" className="chip" aria-label={t.dictation.replayLabel} disabled={!snap.ready || snap.failed} onClick={() => audio!.play()}>
              <Icon name="refresh" size={14} />
              {t.dictation.replay}
            </button>
            {!result && (
              <button type="button" className="chip" aria-pressed={hint} onClick={() => setHint(!hint)}>
                {hint ? t.dictation.hideHint : t.dictation.showHint}
              </button>
            )}
          </div>
          {hint && !result && (
            <div className={d.hint} lang="en" aria-label={t.dictation.hintLabel}>
              {dictationHint(item.en)}
            </div>
          )}
          <div className={`cap ${d.from}`} role={snap.failed || playerFailed ? 'alert' : undefined}>
            {playerFailed
              ? t.dictation.playerFailed
              : snap.failed
                ? t.dictation.failed
                : !snap.ready
                  ? t.dictation.loadingPlayer
                  : t.dictation.from(item.videoTitle)}
          </div>
        </div>
      </div>

      <label className={d.label} htmlFor="dictation-answer">
        {t.dictation.answer}
      </label>
      {result ? (
        <ResultView result={result} typed={text} />
      ) : (
        <>
          <textarea
            id="dictation-answer"
            className={d.input}
            rows={3}
            lang="en"
            autoComplete="off"
            autoCorrect="off"
            autoCapitalize="sentences"
            spellCheck={false}
            placeholder={t.dictation.placeholder}
            value={text}
            onChange={(e) => setText(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === 'Enter' && !e.shiftKey && !e.nativeEvent.isComposing) {
                e.preventDefault();
                check();
              }
            }}
          />
          <div className={`cap ${d.keys}`}>{t.dictation.enterHint}</div>
        </>
      )}

      {result && (
        <>
          <Feedback result={result} vi={item.vi} missed={missed && { word: missed.word, meaning: shortMeaning(missed.entry.meaning) }} />
          {missed && (
            <div className={`card ${d.missed}`}>
              <span className={d.missedIc}>
                <Icon name={saved ? 'bookmarkFill' : 'bookmark'} size={18} />
              </span>
              <div className="grow" style={{ minWidth: 0 }}>
                <div>
                  <b lang="en">{headword(missed.entry.lemma, missed.entry)}</b>
                  {missed.entry.pos && <span className="cap"> {posLabel(t.words.pos, missed.entry.pos)}</span>}
                </div>
                <div className={`vi ${d.clamp}`} lang="vi">
                  {missed.entry.meaning}
                </div>
              </div>
              <button type="button" className={`btn sm ${saved ? 'tonal' : 'primary'}`} aria-pressed={saved} onClick={save}>
                {saved ? t.dictation.savedWord : t.dictation.saveWord}
              </button>
            </div>
          )}
        </>
      )}

      {/* Pressing Check keeps the answer focused: on phones a blur would bring the tab bar back
          and move these buttons out from under the finger before the tap lands. */}
      <div className={d.actions} onMouseDown={(e) => e.preventDefault()}>
        {result ? (
          <button ref={next} type="button" className="btn primary lg" onClick={goNext}>
            {t.dictation.next}
          </button>
        ) : (
          <button type="button" className="btn primary lg" disabled={text.trim() === ''} onClick={check}>
            {t.dictation.check}
          </button>
        )}
      </div>

      {limit && <LimitDialog onClose={closeLimit} />}
      {leaving && (
        <Dialog label={t.dictation.leaveTitle} onClose={() => setLeaving(false)} sheetOnPhone>
          <h2 className={d.dlgT}>{t.dictation.leaveTitle}</h2>
          <p className="muted" style={{ marginTop: 6 }}>
            {t.dictation.leaveBody}
          </p>
          <div className="row" style={{ gap: 8, marginTop: 20, justifyContent: 'flex-end' }}>
            <button type="button" className="btn tonal" data-autofocus onClick={() => setLeaving(false)}>
              {t.dictation.stay}
            </button>
            <button type="button" className="btn primary" onClick={close}>
              {t.dictation.leave}
            </button>
          </div>
        </Dialog>
      )}
    </div>
  );
}

/** Words joined by spaces, each with its own class. */
function Line({ words }: { words: [string, string | undefined][] }) {
  return words.map(([text, cls], i) => (
    <Fragment key={i}>
      {i > 0 && ' '}
      {cls ? <span className={cls}>{text}</span> : text}
    </Fragment>
  ));
}

const wroteWord = (tk: DictationToken): [string, string | undefined] => {
  switch (tk.mark) {
    case 'correct':
      return [tk.text, undefined];
    case 'typo':
      return [tk.typed, d.slip];
    case 'missing':
      return ['…', d.gap];
    default:
      return [tk.typed, d.wrong];
  }
};

const sentenceWord = (tk: DictationToken): [string, string | undefined] => [
  tk.text,
  tk.mark === 'correct' ? undefined : tk.mark === 'typo' ? d.slip : tk.mark === 'missing' ? `${d.green} ${d.miss}` : d.green,
];

/**
 * The checked answer as two lines: what the learner wrote (wrong and extra words struck
 * through in red), then the sentence (missed or wrong words in green, missing ones
 * underlined). A perfect answer is just the sentence. A small spelling slip counts as
 * right and gets a wavy gold underline, explained by a key.
 */
function ResultView({ result, typed }: { result: DictationResult; typed: string }) {
  const t = useT();
  const locale = useLocale();
  const hasSlip = result.tokens.some((tk) => tk.mark === 'typo');
  const hasMiss = result.tokens.some((tk) => tk.mark === 'wrong' || tk.mark === 'missing');
  const box = useRef<HTMLDivElement>(null);
  // After Check the result comes into view (on small phones it starts below the fold).
  // Braces matter: newer browsers return a Promise from scrollIntoView, which React would take as the cleanup.
  useEffect(() => {
    box.current!.scrollIntoView({ block: 'start', behavior: 'smooth' });
  }, []);
  return (
    <div ref={box} className={d.result} lang="en" aria-live="polite">
      {/* What they typed stays on screen, a perfect answer too, next to the sentence. */}
      <div className="over">{t.dictation.wrote}</div>
      <div className={d.line} data-testid="wrote">
        {/* Perfect: their own words exactly as typed (capitals, punctuation); else word by word with marks. */}
        {result.perfect ? typed.trim() : <Line words={result.tokens.map(wroteWord)} />}
      </div>
      <div className="over" style={{ marginTop: 12 }}>
        {t.dictation.sentence}
      </div>
      <div className={d.line} data-testid="sentence">
        <Line words={result.tokens.filter((tk) => tk.mark !== 'extra').map(sentenceWord)} />
      </div>
      {hasSlip && (
        <div className={`cap ${d.key}`} lang={locale}>
          {hasMiss && (
            <>
              <span className={d.green}>{t.dictation.keyGreen}</span>
              {t.dictation.keyGreenText}
            </>
          )}
          <span className={d.slip}>{t.dictation.keyWavy}</span>
          {t.dictation.keyWavyText}
        </div>
      )}
    </div>
  );
}

function Feedback({ result, vi, missed }: { result: DictationResult; vi: string; missed: { word: string; meaning: string } | null }) {
  const t = useT();
  const good = isGood(result);
  return (
    <div className={`${d.feedback} ${good ? d.good : ''}`}>
      <Icon name={good ? 'check' : 'headphones'} size={18} />
      <div className="grow">
        <div>
          <b>{result.perfect ? t.dictation.perfect : t.dictation.score(result.right, result.total)}</b>
          {!good && t.dictation.listenAgain}
          {missed && (
            <>
              {t.dictation.means(missed.word)}
              <span className="vi">{missed.meaning}</span>.
            </>
          )}
        </div>
        {vi && (
          <div className="vi" lang="vi" style={{ marginTop: 6 }}>
            {vi}
          </div>
        )}
      </div>
    </div>
  );
}

function reviewLine(t: Messages, s: LearnerState, now: number) {
  const due = dueCount(s, now);
  if (s.words.length === 0) return t.dictation.limitReviewNone;
  return due === 0 ? t.dictation.limitReviewSaved(s.words.length) : t.dictation.limitReviewDue(due);
}

/** "That's 5 dictation sentences today": Premium (opens with the app), review words, or come back tomorrow. */
function LimitDialog({ onClose }: { onClose: (c: LimitChoice) => void }) {
  const t = useT();
  const href = useHref();
  const locale = useLocale();
  const now = useClock();
  const s = useLearner(selectAll);
  const used = Math.min(FREE.dictationPerDay, dictationUsed(s, now));
  const notify = landingPage(locale === 'vi' ? '/vi#pricing' : '/#pricing');
  const n = FREE.dictationPerDay;
  return (
    <Dialog label={t.dictation.limitTitle(n)} onClose={() => onClose('dismiss')} sheetOnPhone>
      <div className="row" style={{ gap: 12, alignItems: 'flex-start' }}>
        <span className={d.limitIc}>
          <Icon name="headphones" size={22} />
        </span>
        <div className="grow">
          <h2 className={d.dlgT}>{t.dictation.limitTitle(n)}</h2>
          <div className="row" style={{ gap: 8, marginTop: 10 }}>
            <div className={`${d.meter} grow`}>
              <i style={{ width: `${(used / n) * 100}%` }} />
            </div>
            <span className="cap tnum" style={{ fontWeight: 700 }}>
              {t.dictation.limitUsed(used, n)}
            </span>
          </div>
        </div>
      </div>
      <p className="cap" style={{ marginTop: 12, fontSize: 13, lineHeight: '19px' }}>
        {t.dictation.limitBody(n)}
      </p>
      <div className={d.options}>
        <a href={notify} target="_blank" rel="noopener" className={`${d.option} ${d.primary}`}>
          <Icon name="crown" size={20} />
          <span className="grow">
            <b>{t.dictation.limitPremium}</b>
            <span className="cap">{t.dictation.limitPremiumSub}</span>
          </span>
          <Icon name="chevRight" size={18} />
        </a>
        <Link href={href(s.words.length > 0 && dueCount(s, now) > 0 ? '/words/review' : '/words')} className={d.option}>
          <Icon name="cards" size={20} />
          <span className="grow">
            <b>{t.dictation.limitReview}</b>
            <span className="cap">{reviewLine(t, s, now)}</span>
          </span>
          <Icon name="chevRight" size={18} />
        </Link>
        <button type="button" className={d.option} onClick={() => onClose('tomorrow')}>
          <Icon name="clock" size={20} />
          <span className="grow">
            <b>{t.dictation.limitTomorrow}</b>
            <span className="cap">{t.dictation.limitTomorrowSub(n)}</span>
          </span>
        </button>
      </div>
    </Dialog>
  );
}
