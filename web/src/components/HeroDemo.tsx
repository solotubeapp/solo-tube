'use client';

import { Fragment, useCallback, useEffect, useRef, useState } from 'react';
import demo from '@/content/demo.json';
import type { Landing } from '@/content/landing';
import { formatDuration } from '@/lib/format';
import { youtubeThumb } from '@/lib/thumbs';
import { IconBookmark, IconCheck, IconSpeaker } from './Icons';
import { LogoMark } from './Logo';
import styles from './HeroDemo.module.css';

// A static, interactive mock of the Solo Tube player with real sample data (one cue
// window of a real video, its bilingual subtitles and dictionary entries). The real
// player is the Flutter web app; nothing here plays YouTube media.

type Word = (typeof demo.words)[keyof typeof demo.words];
const WORDS = demo.words as Record<string, Word>;
const START = demo.cues.findIndex((c) => /productivity/i.test(c.en) && c.i > 16);
const INITIAL = START < 0 ? 0 : START;
const STEP_MS = 2600;

/** Splits a line into plain text and dictionary words (as buttons). */
function tokens(text: string): { text: string; word?: string }[] {
  const out: { text: string; word?: string }[] = [];
  const re = /[A-Za-z']+/g;
  let last = 0;
  for (let m = re.exec(text); m; m = re.exec(text)) {
    const w = m[0].toLowerCase();
    if (!WORDS[w]) continue;
    if (m.index > last) out.push({ text: text.slice(last, m.index) });
    out.push({ text: m[0], word: w });
    last = m.index + m[0].length;
  }
  if (last < text.length) out.push({ text: text.slice(last) });
  return out;
}

export function HeroDemo({ t }: { t: Landing['demo'] }) {
  const [active, setActive] = useState(INITIAL);
  const [word, setWord] = useState<string>('productivity');
  const [saved, setSaved] = useState(false);
  const [auto, setAuto] = useState(true);
  const listRef = useRef<HTMLOListElement>(null);
  const audioRef = useRef<HTMLAudioElement | null>(null);
  const posterRef = useRef<HTMLImageElement>(null);
  const cue = demo.cues[active] ?? demo.cues[0]!;
  const entry = WORDS[word] ?? WORDS.productivity!;

  // A thumbnail that failed before hydration never fires onError: check once on mount.
  useEffect(() => {
    const img = posterRef.current;
    if (img && img.complete && img.naturalWidth === 0) img.style.visibility = 'hidden';
  }, []);

  // Auto-advance like a playing video, unless the visitor prefers reduced motion,
  // the tab is hidden or they started interacting.
  useEffect(() => {
    if (!auto || window.matchMedia('(prefers-reduced-motion: reduce)').matches) return;
    const id = window.setInterval(() => {
      if (!document.hidden) setActive((i) => (i + 1) % demo.cues.length);
    }, STEP_MS);
    return () => window.clearInterval(id);
  }, [auto]);

  // Keep the active line in view inside the fixed-height transcript (no page scroll).
  useEffect(() => {
    const list = listRef.current;
    const el = list?.children[active] as HTMLElement | undefined;
    if (!list || !el) return;
    list.scrollTo({ top: Math.max(0, el.offsetTop - list.clientHeight / 2 + el.clientHeight / 2), behavior: 'smooth' });
  }, [active]);

  const pick = useCallback((w: string, line?: number) => {
    setAuto(false);
    setWord(w);
    setSaved(false);
    if (line !== undefined) setActive(line);
  }, []);

  const play = () => {
    audioRef.current?.pause();
    const a = new Audio(entry.audio);
    audioRef.current = a;
    void a.play().catch(() => undefined);
  };

  const elapsed = cue.s;
  const progress = Math.min(100, (elapsed / demo.video.duration_sec) * 100);

  return (
    <figure className={styles.demo} aria-label={t.label}>
      <div className={styles.device}>
        <div className={styles.video}>
          <img
            src={youtubeThumb(demo.video.id, 'max')}
            alt=""
            width={1280}
            height={720}
            fetchPriority="high"
            decoding="async"
            className={styles.poster}
            ref={posterRef}
            onError={(e) => {
              e.currentTarget.style.visibility = 'hidden';
            }}
          />
          <div className={styles.scrim} />
          <div className={styles.topbar}>
            <span className={styles.brandPill}>
              <LogoMark size={18} id="demo" />
              Solo Tube
            </span>
            <span className={styles.levelPill}>
              {demo.video.cefr} · {t.level} {demo.video.level}
            </span>
          </div>
          <span className={styles.time} aria-hidden="true">
            {formatDuration(elapsed)} / {formatDuration(demo.video.duration_sec)}
          </span>
        </div>

        {/* Portrait player: the bilingual subtitles sit in a band under the picture,
            never over it (overlay is for landscape fullscreen only). */}
        <div className={styles.subs} aria-live="off">
          <p className={styles.subEn}>{cue.en}</p>
          <p className={styles.subVi} lang="vi">
            {cue.vi}
          </p>
          <div className={styles.progress} aria-hidden="true">
            <span style={{ width: `${progress}%` }} />
          </div>
        </div>

        <div className={styles.body}>
          <div className={styles.panel}>
            <div className={styles.panelHead}>
              <div>
                <p className={styles.videoTitle}>{demo.video.title}</p>
                <p className={styles.channel}>{demo.video.channel}</p>
              </div>
              <span className={styles.hint}>{t.tapHint}</span>
            </div>
            <ol className={styles.lines} ref={listRef}>
              {demo.cues.map((c, i) => (
                <li key={c.i} className={i === active ? styles.lineActive : styles.line} aria-current={i === active ? 'true' : undefined}>
                  <span className={styles.lineTime}>{formatDuration(c.s)}</span>
                  <span className={styles.lineText}>
                    <span className={styles.en}>
                      {tokens(c.en).map((tk, k) =>
                        tk.word ? (
                          <button
                            key={k}
                            type="button"
                            className={tk.word === word ? styles.wordOn : styles.word}
                            onClick={() => pick(tk.word!, i)}
                            aria-pressed={tk.word === word}
                          >
                            {tk.text}
                          </button>
                        ) : (
                          <Fragment key={k}>{tk.text}</Fragment>
                        ),
                      )}
                    </span>
                    <span className={styles.vi} lang="vi">
                      {c.vi}
                    </span>
                  </span>
                </li>
              ))}
            </ol>
          </div>
          <div className={styles.wordCard} role="group" aria-label={entry.lemma}>
            <div className={styles.wordHead}>
              <div>
                <p className={styles.lemma}>{entry.lemma}</p>
                <p className={styles.ipa}>
                  {entry.ipa_us} <span className={styles.pos}>{entry.pos}</span>
                </p>
              </div>
              <button type="button" className={styles.speak} onClick={play} aria-label={`${t.listen}: ${entry.lemma}`}>
                <IconSpeaker size={20} />
              </button>
            </div>
            <p className={styles.meaning} lang="vi">
              {entry.meaning}
            </p>
            <p className={styles.definition} lang="vi">
              {entry.definition}
            </p>
            <p className={styles.tip} lang="vi">
              {entry.tip}
            </p>
            <button type="button" className={saved ? styles.savedBtn : styles.saveBtn} onClick={() => setSaved((s) => !s)} aria-pressed={saved}>
              {saved ? <IconCheck size={18} /> : <IconBookmark size={18} />}
              {saved ? t.saved : t.save}
            </button>
          </div>
        </div>
      </div>
    </figure>
  );
}
