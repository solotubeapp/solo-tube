import { Icon, Logo } from '@solotube/ui';
import { WATCH, ytThumb } from '@/content/demo';
import { fill, type Landing } from '@/content/landing';
import s from './Shot.module.css';

/**
 * A decorative video frame or thumbnail (a CSS background: no broken-image icon when
 * i.ytimg.com is unreachable, and nothing for screen readers to announce).
 */
export function Frame({ src }: { src: string }) {
  return <span className={s.frame} style={{ backgroundImage: `url("${src}")` }} aria-hidden="true" />;
}

/** The caption line of the shot with the clicked word highlighted. */
function Caption() {
  const c = WATCH.cue;
  return (
    <div className={s.caps}>
      <div>
        <span className={`${s.ln} ${s.en}`}>
          {c.before}
          <span className={s.won}>{c.word}</span>
          {c.after}
        </span>
      </div>
      <div>
        <span className={`${s.ln} ${s.vi}`}>{c.vi}</span>
      </div>
    </div>
  );
}

function Audios({ t }: { t: Landing['shot'] }) {
  const e = WATCH.entry;
  return (
    <div className={s.auds}>
      <span className={s.aud}>
        <Icon name="speaker" />
        <span>US</span> {e.ipaUs}
      </span>
      <span className={s.aud}>
        <Icon name="speaker" />
        <span>UK</span> {e.ipaUk}
      </span>
      <span className={s.aud}>
        <Icon name="speaker" />
        {t.slow}
      </span>
    </div>
  );
}

/**
 * Desktop hero shot: the Watch screen cropped to the player (paused, captions on the
 * video, word card for "resources" docked at its right edge) and the learning controls,
 * in a browser frame. A picture of the product: one accessible name, no inner controls.
 */
export function WatchShot({ t, alt, host }: { t: Landing; alt: string; host: string }) {
  const e = WATCH.entry;
  const sh = t.shot;
  return (
    <figure className={s.shot} role="img" aria-label={alt}>
      <div className={s.browser} aria-hidden="true">
        <div className={s.bbar}>
          <i />
          <i />
          <i />
          <div className={s.url}>
            <Icon name="lock" size={12} />
            {host}/watch
          </div>
          <span className={s.bbarEnd} />
        </div>
        <div className={s.stage}>
          <div className={s.player}>
            <Frame src={ytThumb(WATCH.videoId, 'maxres')} />
            <div className={s.grad} />
            <Caption />
            <div className={s.card}>
              <div className={s.cardHead}>
                <span className={s.cardWord}>{e.word}</span>
                <span className={s.lvl}>{e.level} word</span>
                <span className={s.x}>
                  <Icon name="x" size={18} />
                </span>
              </div>
              <div className={s.pos}>
                noun · {sh.plural} <b>{e.lemma}</b>
              </div>
              <Audios t={sh} />
              <div className={s.divider} />
              <div className={s.mean}>{e.meaning}</div>
              <div className={s.def}>{e.definition}</div>
              <div className={s.tip}>
                <Icon name="mic" />
                <span className={s.grow}>{sh.tip}</span>
                <Icon name="chevRight" />
              </div>
              <div className={s.actions}>
                <span className={`${s.act} ${s.actPrimary}`}>
                  <Icon name="bookmark" />
                  {sh.saveWord}
                </span>
                <span className={s.act}>
                  <Icon name="sparkle" />
                  {sh.aiExplain}
                </span>
              </div>
              <div className={s.cardFoot}>
                <span>{sh.alsoAt}</span>
                <span>{sh.lookupsLeft}</span>
              </div>
            </div>
            <div className={s.ctl}>
              <div className={s.bar}>
                <b className={s.buf} style={{ width: '22%' }} />
                <b className={s.played} style={{ width: `${WATCH.progress * 100}%` }} />
                <span className={s.knob} style={{ left: `${WATCH.progress * 100}%` }} />
              </div>
              <div className={s.row}>
                <span className={s.pbtn}>
                  <Icon name="play" />
                </span>
                <span className={s.pbtn}>
                  <Icon name="next" />
                </span>
                <span className={s.pbtn}>
                  <Icon name="volume" />
                </span>
                <span className={s.time}>
                  {WATCH.time} / {WATCH.duration}
                </span>
                <span className={s.hint}>
                  {sh.paused} <span>{sh.pausedHint}</span>
                </span>
                <span className={s.grow} />
                <span className={`${s.pbtn} ${s.ccOn}`}>
                  <Icon name="cc" />
                </span>
                <span className={s.pbtn}>
                  <Icon name="settings" />
                </span>
                <span className={s.pbtn}>
                  <Icon name="theater" />
                </span>
                <span className={s.pbtn}>
                  <Icon name="full" />
                </span>
              </div>
            </div>
          </div>
          <div className={s.lctl}>
            <span className={s.lb}>
              <Icon name="prev" />
              {sh.prev}
            </span>
            <span className={s.lb}>
              {sh.next}
              <Icon name="next" />
            </span>
            <span className={s.lgap} />
            <span className={s.lb}>
              <Icon name="gauge" />
              1x
            </span>
            <span className={`${s.lb} ${s.lbOn}`}>EN</span>
            <span className={`${s.lb} ${s.lbOn}`}>VI</span>
            <span className={s.lgap} />
            <span className={s.lb}>
              <Icon name="loop" />
              {sh.loop}
            </span>
            <span className={s.lb}>
              <Icon name="autopause" />
              {sh.autoPause}
            </span>
            <span className={s.cnt}>{fill(sh.sentence, { n: WATCH.cue.n, total: WATCH.cue.total })}</span>
            <span className={`${s.lb} ${s.sq}`}>
              <Icon name="keyboard" />
            </span>
          </div>
        </div>
      </div>
    </figure>
  );
}

/**
 * Phone shot: the mobile Watch screen with the word card open as a bottom sheet
 * (pronunciation tip open, video paused behind it). Always dark, like the player.
 */
export function PhoneShot({ t, alt, framed = true }: { t: Landing; alt: string; framed?: boolean }) {
  const e = WATCH.entry;
  const sh = t.shot;
  const screen = (
    <div className={s.screen} aria-hidden="true">
      <div className={s.mtop}>
        <Logo size={26} title={null} />
        <span>Solo Tube</span>
        <span className={s.grow} />
        <Icon name="search" />
        <Icon name="bell" />
      </div>
      <div className={s.mplayer}>
        <Frame src={ytThumb(WATCH.videoId, 'hq')} />
        <Caption />
        <div className={s.bar}>
          <b className={s.played} style={{ width: `${WATCH.progress * 100}%` }} />
        </div>
      </div>
      <div className={s.mbody}>
        <div className={s.mtitle}>{WATCH.title}</div>
        <div className={s.mmeta}>{WATCH.channel}</div>
        <div className={s.mlctl}>
          <span className={s.lb}>
            <Icon name="prev" />
          </span>
          <span className={s.lb}>
            <Icon name="next" />
          </span>
          <span className={s.lb}>1x</span>
          <span className={`${s.lb} ${s.lbOn}`}>EN</span>
          <span className={`${s.lb} ${s.lbOn}`}>VI</span>
          <span className={s.lb}>
            <Icon name="loop" />
          </span>
        </div>
      </div>
      <div className={s.scrim} />
      <div className={s.sheet}>
        <div className={s.grab} />
        <div className={s.cardHead}>
          <span className={s.cardWord}>{e.word}</span>
          <span className={s.lvl}>{e.level} word</span>
        </div>
        <div className={s.pos}>
          noun · {sh.plural} <b>{e.lemma}</b>
        </div>
        <Audios t={sh} />
        <div className={s.divider} />
        <div className={s.mean}>{e.meaning}</div>
        <div className={s.def}>{e.definition}</div>
        <div className={s.tip}>
          <div className={s.cardHead}>
            <Icon name="mic" />
            <span className={s.grow}>{sh.tip}</span>
            <Icon name="chevUp" />
          </div>
          <p>{e.tip}</p>
        </div>
        <div className={s.actions}>
          <span className={`${s.act} ${s.actPrimary}`}>
            <Icon name="bookmark" />
            {sh.saveWord}
          </span>
          <span className={s.act}>
            <Icon name="sparkle" />
            {sh.aiExplain}
          </span>
        </div>
      </div>
    </div>
  );
  return (
    <figure className={s.shot} role="img" aria-label={alt}>
      {framed ? <div className={s.phone}>{screen}</div> : <div className={s.mshot}>{screen}</div>}
    </figure>
  );
}
