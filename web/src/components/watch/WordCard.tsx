'use client';

import { Icon } from '@solotube/ui';
import Link from 'next/link';
import { useEffect, useRef, useState } from 'react';
import { useHref, useLocale, useT } from '@/i18n';
import type { Cue } from '@/lib/catalog/types';
import { stamp } from '@/lib/player/rules';
import { landingPage } from '@/lib/public';
import { FREE } from '@/lib/store/learner';
import { formKind, type DictEntry } from '@/lib/words/dict';
import { curly } from '@/lib/words/tokenize';
import { untilMidnight } from './watch-logic';
import w from './Watch.module.css';

/** One AI explanation of a sentence (deploy/web-preview/data/explain/<id>.vi.json). */
export interface Explain {
  meaning: string;
  points: {
    term: string;
    explain: string;
    example?: { en: string; tr: string };
  }[];
  tip: string;
}

export function toExplains(raw: unknown): Map<number, Explain> {
  const out = new Map<number, Explain>();
  const items = raw && typeof raw === 'object' && Array.isArray((raw as { items?: unknown }).items) ? (raw as { items: unknown[] }).items : [];
  for (const it of items) {
    const r = (it ?? {}) as {
      i?: unknown;
      answer?: { meaning?: unknown; points?: unknown; tip?: unknown };
    };
    const a = r.answer;
    if (typeof r.i !== 'number' || !a || typeof a.meaning !== 'string') continue;
    const points = (Array.isArray(a.points) ? a.points : [])
      .map((p: { term?: unknown; explain?: unknown; example?: { en?: unknown; tr?: unknown } }) => ({
        term: String(p?.term ?? ''),
        explain: String(p?.explain ?? ''),
        example: typeof p?.example?.en === 'string' ? { en: p.example.en, tr: String(p.example.tr ?? '') } : undefined,
      }))
      .filter((p) => p.term && p.explain);
    out.set(r.i, {
      meaning: a.meaning,
      points,
      tip: typeof a.tip === 'string' ? a.tip : '',
    });
  }
  return out;
}

export interface WordCardProps {
  variant: 'pop' | 'sheet';
  word: string;
  entry: DictEntry | null;
  cue: Cue;
  saved: boolean;
  /** Lookups used today, counting this one; over the limit hides the meaning. */
  lookupsUsed: number;
  limited: boolean;
  full: boolean;
  also: { index: number; at: number } | null;
  explain: Explain | null | 'loading';
  aiLeft: number;
  onClose(): void;
  onSave(): void;
  onAlso(index: number): void;
  /** Spends one free AI explain and loads the explanations; only called while some are left. */
  onExplain(): void;
}

/** Plays one pronunciation at a time; `playing` is the URL being played. */
function useAudio() {
  const el = useRef<HTMLAudioElement | null>(null);
  const [playing, setPlaying] = useState('');
  useEffect(() => () => el.current?.pause(), []);
  const play = (url: string) => {
    el.current?.pause();
    const a = new Audio(url);
    el.current = a;
    setPlaying(url);
    a.onended = () => setPlaying('');
    a.onerror = () => setPlaying('');
    a.play().catch(() => setPlaying(''));
  };
  return { playing, play };
}

/** The word card: pronunciation, Vietnamese meaning, tip, Save word, AI explain, limits. */
export function WordCard(p: WordCardProps) {
  const t = useT();
  const locale = useLocale();
  const href = useHref();
  const [tipOpen, setTipOpen] = useState(p.variant === 'sheet');
  const [ai, setAi] = useState<'off' | 'on' | 'spent'>('off');
  const { playing, play } = useAudio();
  const e = p.entry;
  const shown = curly(p.word);
  const notify = landingPage(locale === 'vi' ? '/vi#pricing' : '/#pricing');

  const close = (
    <button
      type="button"
      className="ibtn"
      style={{ margin: '-6px -10px 0 0', color: 'var(--t2)' }}
      aria-label={t.common.closeEsc}
      title={t.common.closeEsc}
      onClick={p.onClose}
    >
      <Icon name="x" size={20} />
    </button>
  );

  const kind = e ? formKind(p.word, e) : 'same';
  const head = (
    <div className="row" style={{ alignItems: 'flex-start', gap: 12 }}>
      <div className="grow">
        <div className={w.w} lang="en">
          {shown}
        </div>
        {e && (
          <div className={w.pos}>
            {e.pos}
            {kind !== 'same' && (
              <>
                {' · '}
                {t.word[kind]} <b lang="en">{e.lemma}</b>
              </>
            )}
          </div>
        )}
      </div>
      {close}
    </div>
  );

  const audio = e && (
    <div className="row" style={{ gap: 6, marginTop: 12, flexWrap: 'wrap' }}>
      {e.audio.us && (
        <button type="button" className={`${w.aud} ${playing === e.audio.us ? w.audOn : ''}`} aria-label={t.word.us} onClick={() => play(e.audio.us)}>
          <Icon name="speaker" size={15} />
          <b>US</b>
          {e.ipaUs}
        </button>
      )}
      {e.audio.uk && !p.limited && (
        <button type="button" className={`${w.aud} ${playing === e.audio.uk ? w.audOn : ''}`} aria-label={t.word.uk} onClick={() => play(e.audio.uk)}>
          <Icon name="speaker" size={15} />
          <b>UK</b>
          {e.ipaUk}
        </button>
      )}
      {e.audio.usSlow && !p.limited && (
        <button
          type="button"
          className={`${w.aud} ${playing === e.audio.usSlow ? w.audOn : ''}`}
          aria-label={t.word.slowLabel}
          onClick={() => play(e.audio.usSlow)}
        >
          <Icon name="speaker" size={15} />
          {t.word.slow}
        </button>
      )}
    </div>
  );

  const saveBtn = (
    <button type="button" className={`btn grow ${p.saved ? `tonal ${w.popTonal}` : 'primary'}`} onClick={p.onSave} aria-pressed={p.saved}>
      <Icon name={p.saved ? 'bookmarkFill' : 'bookmark'} size={17} />
      {p.saved ? t.word.saved : t.word.save}
    </button>
  );

  if (ai !== 'off') {
    const x = p.explain;
    return (
      <div>
        <div className="row" style={{ gap: 8 }}>
          <button type="button" className="ibtn" style={{ marginLeft: -10 }} aria-label={t.ai.back} title={t.ai.back} onClick={() => setAi('off')}>
            <Icon name="chevLeft" size={20} />
          </button>
          <div className="grow row" style={{ gap: 8, fontWeight: 700 }}>
            <Icon name="sparkle" size={18} />
            {t.ai.title}
          </div>
          {close}
        </div>
        <div className="cap" style={{ marginTop: 8, fontSize: 13 }} lang="en">
          “{curly(p.cue.en)}”
        </div>
        {ai === 'spent' ? (
          <div className={w.limit} style={{ fontSize: 13, lineHeight: '19px' }}>
            {t.ai.limit}
          </div>
        ) : x === 'loading' ? (
          <div className="sk" style={{ height: 80, marginTop: 12 }} />
        ) : !x ? (
          <div className={w.limit} style={{ fontSize: 13 }}>
            {t.ai.missing}
          </div>
        ) : (
          <div lang="vi">
            <div className="over" style={{ marginTop: 12 }}>
              {t.ai.meaning}
            </div>
            <div style={{ marginTop: 4, lineHeight: '21px', fontSize: 14 }}>{x.meaning}</div>
            {x.points.map((pt) => (
              <div key={pt.term} className={w.aiPoint}>
                <div className={w.aiTerm} lang="en">
                  {pt.term}
                </div>
                <div style={{ fontSize: 13, lineHeight: '19px', marginTop: 2 }}>{pt.explain}</div>
                {pt.example && (
                  <div className={w.aiEx}>
                    <div lang="en">{pt.example.en}</div>
                    <div style={{ color: 'var(--gold)' }}>{pt.example.tr}</div>
                  </div>
                )}
              </div>
            ))}
            {x.tip && (
              <div className={w.tipTx} style={{ marginTop: 12 }}>
                {x.tip}
              </div>
            )}
            <div className="cap" style={{ marginTop: 10 }}>
              {t.ai.left(p.aiLeft, FREE.aiExplains)}
            </div>
          </div>
        )}
      </div>
    );
  }

  if (p.limited) {
    const { h, m } = untilMidnight(new Date());
    return (
      <div>
        {head}
        {audio}
        <div className={w.limit} style={{ padding: 16, marginTop: 16 }}>
          <div className="row" style={{ gap: 12 }}>
            <span className={w.limitIc}>
              <Icon name="clock" size={20} />
            </span>
            <div className="grow">
              <div style={{ fontWeight: 700, fontSize: 15, lineHeight: '20px' }}>{t.word.limitTitle(FREE.lookupsPerDay)}</div>
              <div className="cap" style={{ marginTop: 2, fontSize: 13 }}>
                {t.word.limitReset(h, m)}
              </div>
            </div>
          </div>
          <div className="row" style={{ gap: 8, marginTop: 12 }}>
            <div className={`${w.meter} grow`} style={{ marginTop: 0 }}>
              <i className={w.f} />
            </div>
            <span className="cap tnum" style={{ fontWeight: 700 }}>
              {FREE.lookupsPerDay}/{FREE.lookupsPerDay}
            </span>
          </div>
        </div>
        <div className="cap" style={{ marginTop: 12, fontSize: 13, lineHeight: '19px' }}>
          {t.word.limitBody}
        </div>
        <div className="row" style={{ gap: 8, marginTop: 16 }}>
          {saveBtn}
          <a href={notify} className={`btn tonal grow ${w.popTonal}`} target="_blank" rel="noopener">
            <Icon name="mail" size={17} />
            {t.common.notifyMe}
          </a>
        </div>
      </div>
    );
  }

  return (
    <div>
      {head}
      {audio}
      <div className="divider" style={{ margin: '14px 0' }} />
      {e ? (
        <div lang="vi">
          <div className={w.mean}>{e.meaning}</div>
          {e.definition && <div className={w.def}>{e.definition}</div>}
        </div>
      ) : (
        <div>
          <div style={{ fontWeight: 700 }}>{t.word.notInDict}</div>
          <div className="cap" style={{ fontSize: 13, marginTop: 2 }}>
            {t.word.notInDictBody}
          </div>
          {p.cue.vi && (
            <div className={w.def} style={{ marginTop: 8 }} lang="vi">
              {p.cue.vi}
            </div>
          )}
        </div>
      )}
      {e?.tip &&
        (tipOpen ? (
          <div className={w.tip}>
            <div className={w.tipLab}>
              <Icon name="mic" size={13} />
              {t.word.tip}
            </div>
            <div className={w.tipTx} lang="vi">
              {e.tip}
            </div>
          </div>
        ) : (
          <button type="button" className={w.tiprow} aria-expanded={false} onClick={() => setTipOpen(true)}>
            <Icon name="mic" size={15} />
            {t.word.tip}
            <span className="grow" />
            <Icon name="chevRight" size={16} />
          </button>
        ))}
      {p.full && !p.saved ? (
        <>
          <div className={w.limit}>
            <div className="row" style={{ gap: 8, fontWeight: 700, fontSize: 14 }}>
              <span style={{ color: 'var(--gt)' }}>
                <Icon name="bookmark" size={16} />
              </span>
              {t.word.fullTitle}
              <span className="grow" />
              <span className="tnum cap" style={{ fontWeight: 600 }}>
                {FREE.savedWords} / {FREE.savedWords}
              </span>
            </div>
            <div className={w.meter} style={{ marginTop: 10 }}>
              <i className={w.f} />
            </div>
            <div className="cap" style={{ marginTop: 8, lineHeight: '17px', fontSize: 13 }}>
              {t.word.fullBody}
            </div>
          </div>
          <div className="row" style={{ gap: 8, marginTop: 12 }}>
            <Link href={href('/words')} className="btn primary grow">
              {t.word.manage}
            </Link>
            <a href={notify} className={`btn tonal grow ${w.popTonal}`} target="_blank" rel="noopener">
              <Icon name="mail" size={16} />
              {t.common.notifyMe}
            </a>
          </div>
        </>
      ) : (
        <div className="row" style={{ gap: 8, marginTop: 12 }}>
          {saveBtn}
          <button
            type="button"
            className={`btn tonal grow ${w.popTonal}`}
            onClick={() => {
              if (p.aiLeft <= 0) return setAi('spent');
              p.onExplain();
              setAi('on');
            }}
          >
            <Icon name="sparkle" size={17} />
            {t.word.ai}
          </button>
        </div>
      )}
      <div className={w.foot}>
        {p.also ? (
          <button type="button" className={w.linkBtn} onClick={() => p.onAlso(p.also!.index)}>
            {t.word.alsoAt(stamp(p.also.at))}
          </button>
        ) : (
          <span />
        )}
        <span>{t.word.lookupsLeft(Math.max(0, FREE.lookupsPerDay - p.lookupsUsed), FREE.lookupsPerDay)}</span>
      </div>
    </div>
  );
}
