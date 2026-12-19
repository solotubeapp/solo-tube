'use client';

import { Icon } from '@solotube/ui';
import Link from 'next/link';
import {
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  useSyncExternalStore,
  type KeyboardEvent as ReactKeyboardEvent,
  type PointerEvent as ReactPointerEvent,
  type RefObject,
} from 'react';
import { useT } from '@/i18n';
import type { Cue, VideoCard } from '@/lib/catalog/types';
import { youtubeThumb } from '@/lib/catalog/thumbs';
import { clock, cropFrame } from '@/lib/player/rules';
import type { PlayerSession, PlayerSnapshot } from '@/lib/player/session';
import { lemmaOf, type Dict } from '@/lib/words/dict';
import { curly, tokenize } from '@/lib/words/tokenize';
import { useImageFailed } from '@/components/cards/Avatar';
import w from './Watch.module.css';

export interface WordHit {
  cue: number;
  token: number;
}

const IDLE_MS = 2600;

/** The line on screen: the current cue while it lasts (and while paused, so it can be read). */
export function visibleCue(cues: readonly Cue[], snap: Pick<PlayerSnapshot, 'index' | 'position' | 'playing'>, pinned: number | null): number {
  if (pinned !== null) return pinned;
  const c = cues[snap.index];
  if (!c) return -1;
  return !snap.playing || snap.position <= c.e + 0.3 ? snap.index : -1;
}

/** A subtitle line split into words that can be clicked (curly apostrophes for display). */
export function Words({
  line,
  cue,
  dict,
  saved,
  active,
  onWord,
  focusable = false,
}: {
  line: string;
  cue: number;
  dict: Dict | null;
  saved: ReadonlySet<string>;
  active: WordHit | null;
  onWord?: (hit: WordHit, el: HTMLElement) => void;
  /** Words in the captions on the video are Tab stops (Enter or Space looks one up). */
  focusable?: boolean;
}) {
  const tokens = tokenize(curly(line));
  return (
    <>
      {tokens.map((tk, i) => {
        const sep = i < tokens.length - 1 ? ' ' : '';
        if (!tk.word || !onWord) return tk.text + sep;
        const lemma = dict ? lemmaOf(dict, tk.word) : null;
        const on = active?.cue === cue && active.token === i;
        const cls = `w${on ? ' w-on' : ''}${lemma && saved.has(lemma) ? ' w-saved' : ''}`;
        return (
          <span key={i}>
            <span
              className={cls}
              role="button"
              tabIndex={focusable ? 0 : -1}
              data-word={tk.word}
              onClick={(e) => {
                e.stopPropagation();
                onWord({ cue, token: i }, e.currentTarget);
              }}
              onKeyDown={(e) => {
                if (e.key !== 'Enter' && e.key !== ' ') return;
                e.preventDefault();
                e.stopPropagation();
                onWord({ cue, token: i }, e.currentTarget);
              }}
            >
              {tk.text}
            </span>
            {sep}
          </span>
        );
      })}
    </>
  );
}

function SeekBar({ snap, cue, session, label }: { snap: PlayerSnapshot; cue: Cue | undefined; session: PlayerSession | null; label: string }) {
  const bar = useRef<HTMLDivElement>(null);
  const [drag, setDrag] = useState<number | null>(null);
  // A clip's bar spans the clip only; times are counted from its start.
  const base = snap.range?.start ?? 0;
  const d = snap.range ? snap.range.end - base : snap.duration > 0 ? snap.duration : 1;
  const pos = drag ?? snap.position - base;
  const pct = (x: number) => `${Math.max(0, Math.min(100, (x / d) * 100))}%`;
  const at = (e: ReactPointerEvent) => {
    const r = bar.current!.getBoundingClientRect();
    return Math.max(0, Math.min(1, (e.clientX - r.left) / Math.max(1, r.width))) * d;
  };
  const onKey = (e: ReactKeyboardEvent) => {
    const step = { ArrowLeft: -5, ArrowRight: 5, PageDown: -30, PageUp: 30 }[e.key];
    if (step !== undefined) session?.seekBy(step);
    else if (e.key === 'Home') session?.seekTo(base);
    else if (e.key === 'End') session?.seekTo(base + d);
    else return;
    e.preventDefault();
    e.stopPropagation();
  };
  return (
    <div
      ref={bar}
      className={w.bar}
      role="slider"
      tabIndex={0}
      aria-label={label}
      aria-valuemin={0}
      aria-valuemax={Math.round(d)}
      aria-valuenow={Math.round(pos)}
      aria-valuetext={`${clock(pos)} / ${clock(d)}`}
      onKeyDown={onKey}
      onPointerDown={(e) => {
        e.stopPropagation();
        bar.current!.setPointerCapture?.(e.pointerId);
        setDrag(at(e));
      }}
      onPointerMove={(e) => {
        if (drag !== null) setDrag(at(e));
      }}
      onPointerUp={(e) => {
        if (drag === null) return;
        session?.seekTo(base + at(e));
        setDrag(null);
      }}
      onPointerCancel={() => setDrag(null)}
      onClick={(e) => e.stopPropagation()}
    >
      <div className={w.track}>
        {cue && snap.duration > 0 && <div className={w.seg} style={{ left: pct(cue.s - base), width: pct(cue.e - cue.s) }} />}
        <div className={w.played} style={{ width: pct(pos) }} />
        <div className={w.knob} style={{ left: pct(pos) }} />
      </div>
    </div>
  );
}

function Spinner() {
  return (
    <div className={w.spin}>
      <svg width="56" height="56" viewBox="0 0 50 50" role="img" aria-label="Loading">
        <circle cx="25" cy="25" r="20" fill="none" stroke="rgba(255,255,255,.2)" strokeWidth="5" />
        <path d="M25 5a20 20 0 0 1 20 20" fill="none" stroke="#21CA59" strokeWidth="5" strokeLinecap="round" />
      </svg>
    </div>
  );
}

export function fullscreenOk(): boolean {
  const d = document as Document & { webkitFullscreenEnabled?: boolean };
  return !!(d.fullscreenEnabled || d.webkitFullscreenEnabled);
}

/** The browser may refuse full screen (no user gesture, a policy): nothing to do then. */
const quietly = (p: Promise<void> | undefined) => void p?.catch(() => {});

/** How long the 1 px nudge of the YouTube frame lasts. */
const NUDGE_MS = 100;

export function toggleFullscreen(el: HTMLElement) {
  const d = document as Document & {
    webkitFullscreenElement?: Element;
    webkitExitFullscreen?: () => void;
  };
  const e = el as HTMLElement & { webkitRequestFullscreen?: () => void };
  if (d.fullscreenElement || d.webkitFullscreenElement) {
    if (d.exitFullscreen) quietly(d.exitFullscreen());
    else d.webkitExitFullscreen?.();
  } else if (e.requestFullscreen) quietly(e.requestFullscreen());
  else e.webkitRequestFullscreen?.();
}

/** The next video or clip: where it is, its title, the video whose thumbnail it shows. */
export interface NextItem {
  href: string;
  title: string;
  videoId: string;
  /** "Next video" / "Next clip". */
  label: string;
}

export interface PlayerProps {
  video: VideoCard;
  cues: readonly Cue[];
  host: (el: HTMLDivElement | null) => void;
  box: RefObject<HTMLDivElement | null>;
  session: PlayerSession | null;
  snap: PlayerSnapshot;
  failed: boolean;
  retry: () => void;
  showEn: boolean;
  showVi: boolean;
  onCaptions: () => void;
  dict: Dict | null;
  saved: ReadonlySet<string>;
  active: WordHit | null;
  onWord: (hit: WordHit, el: HTMLElement) => void;
  lookupOpen: boolean;
  theater: boolean;
  /** Theater view toggle (Watch); left out where the page has no theater view (Clips). */
  onTheater?: () => void;
  /** What plays next (end card, the next button, "Similar videos" when this one can't play). */
  next: NextItem | null;
  autoplay: boolean;
  onNext: () => void;
}

/**
 * The video: YouTube's iframe (no controls, never touched) under our own layer, which
 * draws the thumbnail before the start, black bands over the strips where YouTube
 * flashes its title bar and "More videos", the bilingual captions with clickable
 * words, and the control bar. During an ad our layer steps aside so YouTube's Skip
 * button can be reached.
 */
const noSub = () => () => {};

/** Next video card at the end, with a 5 s countdown when autoplay is on. Remounted per ending. */
function EndCard({ next, autoplay, onNext, onReplay }: { next: NextItem; autoplay: boolean; onNext: () => void; onReplay: () => void }) {
  const t = useT();
  const [left, setLeft] = useState<number | null>(autoplay ? 5 : null);
  useEffect(() => {
    if (left === null) return;
    if (left <= 0) {
      onNext();
      return;
    }
    const timer = setTimeout(() => setLeft(left - 1), 1000);
    return () => clearTimeout(timer);
  }, [left, onNext]);
  const { failed: thumbFailed, onError: thumbError, onMount: thumbMount } = useImageFailed();
  return (
    <div className={w.end}>
      <div className={w.endBox}>
        <div className={`thumb ${w.endThumb}`}>
          {!thumbFailed && (
            <img
              ref={thumbMount}
              onError={thumbError}
              src={youtubeThumb(next.videoId)}
              alt=""
              referrerPolicy="no-referrer"
              style={{ width: '100%', height: '100%', objectFit: 'cover' }}
            />
          )}
        </div>
        <div className="grow">
          <div className="cap" style={{ color: '#B0B0B0' }} aria-live="polite">
            {left !== null ? t.watch.upNextIn(Math.max(0, left)) : t.watch.upNext}
          </div>
          <div style={{ fontWeight: 700, marginTop: 4 }} className="clamp2">
            {next.title}
          </div>
          <div className="row" style={{ gap: 8, marginTop: 12, flexWrap: 'wrap' }}>
            <button type="button" className={`btn sm ${w.light}`} onClick={onNext}>
              <Icon name="play" size={16} />
              {t.watch.playNow}
            </button>
            {left !== null && (
              <button type="button" className={`btn sm ${w.darkBtn}`} onClick={() => setLeft(null)}>
                {t.watch.cancel}
              </button>
            )}
            <button type="button" className={`btn sm ${w.darkBtn}`} onClick={onReplay}>
              <Icon name="refresh" size={16} />
              {t.watch.replay}
            </button>
          </div>
        </div>
      </div>
    </div>
  );
}

export function Player({
  video,
  cues,
  host,
  box,
  session,
  snap,
  failed,
  retry,
  showEn,
  showVi,
  onCaptions,
  dict,
  saved,
  active: hit,
  onWord,
  lookupOpen,
  theater,
  onTheater,
  next,
  autoplay,
  onNext,
}: PlayerProps) {
  const t = useT();
  const [active, setActive] = useState(true);
  const [size, setSize] = useState({ w: 0, h: 0 });
  const [isFull, setIsFull] = useState(false);
  const canFull = useSyncExternalStore(noSub, fullscreenOk, () => false);
  const idleTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const { failed: coverFailed, onError: coverError, onMount: coverMount } = useImageFailed();

  // Measured before paint (a layout effect), so the cropped iframe has its final size before
  // YouTube's player starts in it: YouTube keeps the picture at the top if the frame only
  // grows while it is still loading.
  useLayoutEffect(() => {
    const onFs = () => setIsFull(!!document.fullscreenElement);
    document.addEventListener('fullscreenchange', onFs);
    const el = box.current!;
    // Fractional sizes (not clientWidth's rounded ones), so no hairline gap at the edges.
    const measure = () => {
      const r = el.getBoundingClientRect();
      setSize({ w: r.width, h: r.height });
    };
    measure();
    const ro = new ResizeObserver(measure);
    ro.observe(el);
    return () => {
      document.removeEventListener('fullscreenchange', onFs);
      ro.disconnect();
    };
  }, [box]);

  // YouTube does not always lay its picture out again when the frame grows (a full screen
  // switch, a resize while the video loads): the picture then sits too low. A 1 px nudge
  // a moment after every size change sends it one more resize, and it re-centres.
  const [nudge, setNudge] = useState(0);
  useEffect(() => {
    if (size.w === 0) return;
    const timers = [400, 1200].map((ms) =>
      setTimeout(() => {
        setNudge(1);
        timers.push(setTimeout(() => setNudge(0), NUDGE_MS));
      }, ms),
    );
    return () => timers.forEach(clearTimeout);
  }, [size.w, size.h, snap.ad, snap.started]);

  const sleepLater = () => {
    if (idleTimer.current) clearTimeout(idleTimer.current);
    idleTimer.current = setTimeout(() => setActive(false), IDLE_MS);
  };
  const wake = () => {
    setActive(true);
    sleepLater();
  };
  // Controls fade out a moment after playback starts or resumes.
  useEffect(() => {
    if (!snap.playing) return;
    const timer = setTimeout(() => setActive(false), IDLE_MS);
    return () => clearTimeout(timer);
  }, [snap.playing]);
  useEffect(() => () => clearTimeout(idleTimer.current ?? undefined), []);

  const idle = snap.playing && !active && !lookupOpen;
  // Until the box is measured the iframe fills it (no crop yet, nothing playing yet either).
  const crop = size.w > 0 ? cropFrame(size.w, size.h, snap.ad) : null;
  const frame = crop && { ...crop, height: crop.height + nudge };
  const index = visibleCue(cues, snap, hit?.cue ?? null);
  const cue = cues[index];
  const current = cues[snap.index];
  const showCaps = !snap.ad && !snap.unavailable && snap.started && !snap.ended && cue && (showEn || showVi);
  const playLabel = snap.playing ? t.watch.pause : t.watch.play;
  const ready = snap.ready || failed;
  const toggleFull = () => toggleFullscreen(box.current!);

  const onTap = (e: ReactPointerEvent) => {
    // Mouse: a click plays / pauses. Touch: a tap shows the controls first; a tap while
    // they show (or while paused) plays / pauses, like YouTube.
    if (e.pointerType === 'mouse' || !snap.playing || active) session?.togglePlay();
    wake();
  };

  return (
    <div
      ref={box}
      className={`${w.player} ${idle ? w.idle : ''} ${snap.ad ? w.ad : ''}`}
      onPointerMove={(e) => e.pointerType === 'mouse' && wake()}
      onMouseLeave={() => snap.playing && setActive(false)}
      data-state={snap.yt}
    >
      <div ref={host} className={w.yt} style={frame ?? undefined} />
      {snap.mask.thumbnail && !snap.unavailable && (
        <div className={w.cover}>
          {!coverFailed && <img ref={coverMount} onError={coverError} src={youtubeThumb(video.id)} alt="" referrerPolicy="no-referrer" />}
        </div>
      )}
      {snap.mask.dim && <div className={w.dim} />}
      <div className={w.tap} onPointerUp={onTap} onDoubleClick={() => canFull && toggleFull()} aria-hidden="true" />
      {!ready && <Spinner />}
      {ready && !snap.started && !snap.unavailable && !failed && (
        <button type="button" className={w.big} aria-label={t.watch.play} onClick={() => session?.play()}>
          <Icon name="play" size={34} />
        </button>
      )}
      {showCaps && (
        <div className={w.caps} lang="en">
          {showEn && (
            <div className={w.en}>
              <span className={w.ln}>
                <Words line={cue.en} cue={index} dict={dict} saved={saved} active={hit} onWord={onWord} focusable />
              </span>
            </div>
          )}
          {showVi && cue.vi && (
            <div className={w.vi} lang="vi">
              <span className={w.ln}>{cue.vi}</span>
            </div>
          )}
        </div>
      )}
      {snap.ad && <span className={w.adTag}>{t.watch.adLabel}</span>}
      <div className={w.grad} />
      <div className={w.ctl}>
        <SeekBar snap={snap} cue={current} session={session} label={t.watch.seek} />
        <div className={w.row}>
          <button
            type="button"
            className="ibtn"
            aria-label={playLabel}
            title={playLabel}
            onClick={() => session?.togglePlay()}
            disabled={!snap.ready || snap.unavailable}
          >
            <Icon name={snap.playing ? 'pause' : 'play'} size={24} />
          </button>
          {next && (
            <Link href={next.href} className={`ibtn ${w.hideNarrow}`} aria-label={next.label} title={next.label}>
              <Icon name="next" size={22} />
            </Link>
          )}
          <button
            type="button"
            className={`ibtn pt-mouse ${w.hideNarrow}`}
            aria-label={snap.muted ? t.watch.unmute : t.watch.mute}
            title={snap.muted ? t.watch.unmute : t.watch.mute}
            onClick={() => session?.toggleMute()}
          >
            <Icon name={snap.muted ? 'mute' : 'volume'} size={22} />
          </button>
          <span className={w.time}>
            {snap.range
              ? `${clock(snap.position - snap.range.start)} / ${clock(snap.range.end - snap.range.start)}`
              : `${clock(snap.position)} / ${clock(snap.duration)}`}
          </span>
          {lookupOpen && !snap.playing && (
            <span className={w.hint}>
              {t.watch.paused}
              <span className={`${w.hideNarrow} ${w.pausedHint}`}>&nbsp;— {t.watch.pausedHint}</span>
            </span>
          )}
          <span className="grow" />
          <button
            type="button"
            className={`ibtn ${showEn || showVi ? w.ccOn : ''}`}
            aria-label={t.watch.subtitles}
            title={t.watch.subtitles}
            aria-pressed={showEn || showVi}
            onClick={onCaptions}
            disabled={cues.length === 0}
          >
            <Icon name="cc" size={22} />
          </button>
          {onTheater && (
            <button
              type="button"
              className={`ibtn ${w.theaterBtn} ${w.hideNarrow}`}
              aria-label={theater ? t.watch.defaultView : t.watch.theater}
              title={theater ? t.watch.defaultView : t.watch.theater}
              onClick={onTheater}
            >
              <Icon name="theater" size={22} />
            </button>
          )}
          {canFull && (
            <button
              type="button"
              className="ibtn"
              aria-label={isFull ? t.watch.exitFullscreen : t.watch.fullscreen}
              title={isFull ? t.watch.exitFullscreen : t.watch.fullscreen}
              onClick={toggleFull}
            >
              <Icon name={isFull ? 'exitFull' : 'full'} size={21} />
            </button>
          )}
        </div>
      </div>
      {snap.ended && next && !snap.unavailable && <EndCard next={next} autoplay={autoplay} onNext={onNext} onReplay={() => session?.togglePlay()} />}
      {(snap.unavailable || failed) && (
        <div className={w.over} role="alert">
          <span className={w.overIc}>
            <Icon name={failed || snap.loadError ? 'wifiOff' : 'alert'} size={28} />
          </span>
          <div className={w.overT}>{failed ? t.watch.offlineTitle : snap.loadError ? t.watch.stalledTitle : t.watch.unavailableTitle}</div>
          <div className={w.overD}>{failed ? t.watch.offlineBody : snap.loadError ? t.watch.stalledBody : t.watch.unavailableBody}</div>
          <div className={w.overBtns}>
            {failed || snap.loadError ? (
              <button type="button" className={`btn ${w.light}`} onClick={retry}>
                <Icon name="refresh" size={17} />
                {t.common.retry}
              </button>
            ) : (
              <>
                {next && (
                  <Link href={next.href} className={`btn ${w.light}`}>
                    <Icon name="arrowRight" size={17} />
                    {t.watch.similar}
                  </Link>
                )}
                <a
                  href={`https://www.youtube.com/watch?v=${encodeURIComponent(video.id)}`}
                  className={`btn ${w.darkBtn}`}
                  target="_blank"
                  rel="noopener noreferrer"
                >
                  {t.watch.openYoutube}
                </a>
              </>
            )}
          </div>
        </div>
      )}
    </div>
  );
}
