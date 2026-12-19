import { Icon, type IconName, Logo } from '@solotube/ui';
import type { ReactNode } from 'react';
import { CLIP_SCREEN, WATCH, ytThumb } from '@/content/demo';
import { fill, type Landing } from '@/content/landing';
import { Frame } from './Shots';
import p from './PhoneShot.module.css';

/*
 * Phone product shots: the web app's mobile screens (design webapp/watch-mobile and
 * clips-mobile, 390 x 844) drawn in HTML so they stay sharp, translated and in sync with
 * the product. Pictures, not controls: one accessible name, nothing focusable inside.
 */

const TAB_ICONS = ['home', 'clips', 'words', 'library'] as const satisfies readonly IconName[];

const I = ({ name }: { name: IconName }) => <Icon name={name} size={20} />;

/** The caption lines over the video, with one highlighted word. */
function Caps({ before, word, after, vi, saved = false }: { before: string; word: string; after: string; vi: string; saved?: boolean }) {
  return (
    <div className={p.caps}>
      <div>
        <span className={`${p.ln} ${p.en}`} lang="en">
          {before}
          <span className={saved ? p.wSaved : p.wOn}>{word}</span>
          {after}
        </span>
      </div>
      <div>
        <span className={`${p.ln} ${p.vi}`} lang="vi">
          {vi}
        </span>
      </div>
    </div>
  );
}

/** The player: video frame, captions, play/pause row, progress bar. Always dark. */
function Player({ id, playing, time, progress, buffered, caps }: { id: string; playing: boolean; time: string; progress: number; buffered: number; caps: ReactNode }) {
  const pct = `${progress * 100}%`;
  return (
    <div className={p.player}>
      <Frame src={ytThumb(id, 'hq')} />
      <div className={p.pgrad} />
      {caps}
      <div className={p.pctl}>
        <div className={p.prow}>
          <span className={p.pbtn}>
            <I name={playing ? 'pause' : 'play'} />
          </span>
          <span className={p.time}>{time}</span>
          <span className={p.grow} />
          <span className={`${p.pbtn} ${p.ccOn}`}>
            <I name="cc" />
          </span>
          <span className={p.pbtn}>
            <I name="full" />
          </span>
        </div>
        <div className={p.pbar}>
          <b className={p.buf} style={{ width: `${buffered * 100}%` }} />
          <b className={p.pl} style={{ width: pct }} />
          <span className={p.kn} style={{ left: pct }} />
        </div>
      </div>
    </div>
  );
}

/** The six mobile learning controls (no Pause button on phones). */
function Controls({ speed, loop }: { speed: string; loop: boolean }) {
  return (
    <div className={p.lctl}>
      <span className={p.lb}>
        <I name="prev" />
      </span>
      <span className={p.lb}>
        <I name="next" />
      </span>
      <span className={p.lb}>{speed}</span>
      <span className={`${p.lb} ${p.on}`}>EN</span>
      <span className={`${p.lb} ${p.on}`}>VI</span>
      <span className={`${p.lb} ${loop ? p.on : ''}`}>
        <I name="loop" />
      </span>
    </div>
  );
}

function Top({ bell }: { bell: boolean }) {
  return (
    <div className={p.top}>
      <Logo size={26} title={null} />
      <span className={p.brand}>Solo Tube</span>
      <span className={p.grow} />
      <span className={p.ibtn}>
        <I name="search" />
      </span>
      {bell ? (
        <span className={`${p.ibtn} ${p.bdot}`}>
          <I name="bell" />
        </span>
      ) : null}
      <span className={p.ibtn}>
        <span className={p.avUser}>L</span>
      </span>
    </div>
  );
}

function Shot({ alt, framed, theme, children }: { alt: string; framed: boolean; theme: 'page' | 'dark'; children: ReactNode }) {
  const screen = (
    <div className={`${p.screen} ${theme === 'dark' ? p.dark : ''}`} aria-hidden="true">
      {children}
    </div>
  );
  return (
    <figure className={p.shot} role="img" aria-label={alt}>
      {framed ? <div className={p.phone}>{screen}</div> : <div className={p.bare}>{screen}</div>}
    </figure>
  );
}

/**
 * The mobile Watch screen with the word card for "resources" open as a bottom sheet
 * (video paused behind it). Framed in a phone (download card, always dark) or bare
 * (phone hero, follows the page theme; the player stays dark).
 */
export function PhoneShot({ t, alt, framed = true }: { t: Landing; alt: string; framed?: boolean }) {
  const e = WATCH.entry;
  const sh = t.shot;
  const c = WATCH.cue;
  return (
    <Shot alt={alt} framed={framed} theme={framed ? 'dark' : 'page'}>
      <Top bell />
      <Player
        id={WATCH.videoId}
        playing={false}
        time={`${WATCH.time} / ${WATCH.duration}`}
        progress={WATCH.progress}
        buffered={0.22}
        caps={<Caps before={c.before} word={c.word} after={c.after} vi={c.vi} />}
      />
      <Controls speed="1x" loop={false} />
      <div className={p.info}>
        <div className={p.title} lang="en">
          {WATCH.title}
        </div>
        <div className={p.meta}>
          <span className={p.lvl}>B2+</span>
          <span className={p.cap}>{sh.challenge} · 6:38 · 2019</span>
        </div>
      </div>
      <div className={p.channel}>
        <span className={p.av}>C</span>
        <span className={p.grow}>
          <span className={p.chName}>{WATCH.channel}</span>
          <span className={p.cap}>{sh.channelMeta}</span>
        </span>
        <span className={p.follow}>{sh.follow}</span>
      </div>
      <div className={p.scrim} />
      <div className={p.sheet}>
        <div className={p.grab} />
        <div className={p.head}>
          <span className={p.grow}>
            <span className={p.w} lang="en">
              {e.word}
            </span>
            <span className={p.pos}>
              {sh.noun} · {sh.plural} <b lang="en">{e.lemma}</b>
            </span>
          </span>
          <span className={`${p.lvl} ${p.lvlWord}`}>{fill(sh.levelWord, { level: e.level })}</span>
          <span className={p.x}>
            <I name="x" />
          </span>
        </div>
        <div className={p.auds}>
          <span className={p.aud}>
            <Icon name="speaker" size={14} />
            <b>US</b>
            {e.ipaUs}
          </span>
          <span className={p.aud}>
            <Icon name="speaker" size={14} />
            <b>UK</b>
            {e.ipaUk}
          </span>
          <span className={p.aud}>
            <Icon name="speaker" size={14} />
            {sh.slow}
          </span>
        </div>
        <div className={p.divider} />
        <div className={p.mean} lang="vi">
          {e.meaning}
        </div>
        <div className={p.def} lang="vi">
          {e.definition}
        </div>
        <div className={p.tip}>
          <div className={p.lab}>
            <Icon name="mic" size={14} />
            {sh.tip}
          </div>
          <div className={p.tx} lang="vi">
            {e.tip}
          </div>
        </div>
        <div className={p.actions}>
          <span className={`${p.btn} ${p.primary}`}>
            <I name="bookmark" />
            {sh.saveWord}
          </span>
          <span className={`${p.btn} ${p.tonal}`}>
            <I name="sparkle" />
            {sh.aiExplain}
          </span>
        </div>
        <div className={p.foot}>
          <span>{sh.alsoAt}</span>
          <span>{sh.lookupsLeft}</span>
        </div>
      </div>
    </Shot>
  );
}

/** The mobile Clips screen (playing at 0.75x, looping a sentence), for the download card on phones. */
export function ClipsShot({ t, alt }: { t: Landing; alt: string }) {
  const sh = t.shot;
  const cl = sh.clips;
  const c = CLIP_SCREEN.cue;
  return (
    <Shot alt={alt} framed theme="dark">
      <Top bell={false} />
      <div className={p.chips}>
        {cl.chips.map((x, i) => (
          <span key={x} className={`${p.chip} ${i === 0 ? p.chipOn : ''}`}>
            {x}
          </span>
        ))}
      </div>
      <Player
        id={CLIP_SCREEN.videoId}
        playing
        time={`${CLIP_SCREEN.time} / ${CLIP_SCREEN.duration}`}
        progress={CLIP_SCREEN.progress}
        buffered={0.7}
        caps={<Caps before={c.before} word={c.word} after={c.after} vi={c.vi} saved />}
      />
      <Controls speed="0.75x" loop />
      <div className={p.info}>
        <div className={p.title} lang="en">
          {CLIP_SCREEN.title}
        </div>
        <div className={p.meta}>
          <span className={`${p.av} ${p.avSmall}`}>V</span>
          <span className={p.cap}>
            {CLIP_SCREEN.channel} · {CLIP_SCREEN.source} · {sh.challenge}
          </span>
        </div>
      </div>
      <div className={p.clipBtns}>
        <span className={`${p.btn} ${p.tonal}`}>
          <I name="cards" />
          {cl.words}
        </span>
        <span className={`${p.btn} ${p.tonal} ${p.savedBtn}`}>
          <I name="bookmarkFill" />
          {cl.saved}
        </span>
        <span className={`${p.btn} ${p.tonal}`}>
          <I name="share" />
          {cl.share}
        </span>
      </div>
      <div className={p.nextCard}>
        <span className={p.nextThumb}>
          <Frame src={ytThumb(CLIP_SCREEN.next.videoId, 'mq')} />
        </span>
        <span className={p.grow}>
          <span className={p.nextLabel}>{cl.next}</span>
          <span className={p.nextTitle} lang="en">
            {CLIP_SCREEN.next.title}
          </span>
        </span>
        <I name="chevUp" />
      </div>
      <div className={p.mnav}>
        {TAB_ICONS.map((icon, i) => (
          <span key={icon} className={i === 1 ? p.navOn : undefined}>
            <I name={icon} />
            {cl.tabs[i]}
          </span>
        ))}
      </div>
    </Shot>
  );
}
