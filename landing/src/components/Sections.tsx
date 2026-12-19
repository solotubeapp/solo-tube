import { Icon, Logo } from '@solotube/ui';
import {
  AI_DEMO,
  CLICK_DEMO,
  CLIP_DEMO,
  FIT_DEMO,
  FIT_LABELS,
  FLASH_DEMO,
  FLASHCARDS,
  SUBTITLE_DEMO,
  WORD_DEMO,
  ytThumb,
} from '@/content/demo';
import { fill, type Landing } from '@/content/landing';
import type { LibraryStats } from '@/lib/library';
import { libraryMonth } from '@/lib/library';
import { AudioChip } from './AudioChip';
import l from './Landing.module.css';
import { NotifyForm } from './NotifyForm';
import { ClipsShot, PhoneShot } from './PhoneShots';
import { Frame } from './Shots';
import { Pointer } from './Pointer';

const Check = () => <Icon name="check" size={14} strokeWidth={2.6} className={l.check} />;

/** A real YouTube thumbnail (16:9 crop), straight from i.ytimg.com. */
export function Thumb({ id, size = 'mq', className, children }: { id: string; size?: 'mq' | 'hq'; className?: string; children?: React.ReactNode }) {
  return (
    <div className={`thumb ${className ?? ''}`}>
      <Frame src={ytThumb(id, size)} />
      {children}
    </div>
  );
}

export function Library({ t, stats }: { t: Landing; stats: LibraryStats }) {
  // No data (a build without the library export): show nothing rather than zeros.
  if (stats.videos === 0) return null;
  const n = (v: number) => v.toLocaleString(t.locale === 'vi' ? 'vi-VN' : 'en-US');
  const values = [stats.videos, stats.clips, stats.lines, stats.words];
  const month = libraryMonth(stats.exportedAt, t.locale);
  return (
    <section className={l.library} aria-labelledby="library-title">
      <div className={l.wrap}>
        <div className={l.libHead}>
          <h2 className={l.kick} id="library-title">
            {t.library.kicker}
          </h2>
          {month ? <span className={l.libNote}>{fill(t.library.note, { month })}</span> : null}
        </div>
        <dl className={l.proof}>
          {values.map((v, i) => (
            <div key={t.library.labels[i]}>
              <dt>{t.library.labels[i]}</dt>
              <dd>{n(v)}</dd>
            </div>
          ))}
        </dl>
      </div>
    </section>
  );
}

function Tile({ title, body, span, children }: { title: React.ReactNode; body: React.ReactNode; span?: 2 | 3; children: React.ReactNode }) {
  return (
    <div className={`${l.tile} ${span === 2 ? l.span2 : span === 3 ? l.span3 : ''}`}>
      <h3>{title}</h3>
      <p>{body}</p>
      <div className={l.dm}>{children}</div>
    </div>
  );
}

export function Features({ t }: { t: Landing }) {
  const f = t.features;
  const sh = t.shot;
  return (
    <section className={l.sec} id="features" aria-labelledby="features-title">
      <div className={l.wrap}>
        <div className={l.center}>
          <div className={l.kick}>{f.kicker}</div>
          <h2 className={l.sh2} id="features-title">
            <span>{f.title[0]}</span> <span>{f.title[1]}</span>
          </h2>
        </div>
        <div className={l.bento}>
          <Tile title={f.subtitles.title} body={f.subtitles.body} span={2}>
            <div className={l.frame} role="img" aria-label={f.subtitles.frameAlt}>
              <Frame src={ytThumb(SUBTITLE_DEMO.videoId, 'hq')} />
              <div className={l.frameShade} />
              <div className={l.frameCaps} aria-hidden="true">
                <div>
                  <span className={`${l.ln} ${l.lnEn}`}>
                    {SUBTITLE_DEMO.before}
                    <span className={l.hl}>{SUBTITLE_DEMO.word}</span>
                    {SUBTITLE_DEMO.after}
                  </span>
                </div>
                <div>
                  <span className={`${l.ln} ${l.lnVi}`}>{SUBTITLE_DEMO.vi}</span>
                </div>
              </div>
            </div>
            <div className={l.frameHint}>
              <span className={`lvl ${l.chipLvl}`}>EN ✓</span>
              <span className={`lvl ${l.chipLvl}`}>VI ✓</span>
              <span>{f.subtitles.hint}</span>
            </div>
          </Tile>

          <Tile title={<Pointer text={f.click.title} />} body={f.click.body}>
            <div className={l.wordCard} lang="en">
              <div className={l.wordHead}>
                <strong>{WORD_DEMO.word}</strong>
                <span lang={t.locale}>{f.click.noun}</span>
              </div>
              <div className={l.auds}>
                <AudioChip className={l.aud} src={WORD_DEMO.audio.us} label={fill(sh.listen.us, { word: WORD_DEMO.word })}>
                  US {WORD_DEMO.ipaUs}
                </AudioChip>
                <AudioChip className={l.aud} src={WORD_DEMO.audio.uk} label={fill(sh.listen.uk, { word: WORD_DEMO.word })}>
                  UK {WORD_DEMO.ipaUk}
                </AudioChip>
                <AudioChip className={l.aud} src={WORD_DEMO.audio.slow} label={fill(sh.listen.slow, { word: WORD_DEMO.word })}>
                  <span lang={t.locale}>{sh.slow}</span>
                </AudioChip>
              </div>
              <div className={l.wordVi} lang="vi">
                {WORD_DEMO.meaning}
              </div>
              <div className={l.wordTip} lang="vi">
                {WORD_DEMO.tip}
              </div>
            </div>
          </Tile>

          <Tile title={f.pace.title} body={f.pace.body}>
            <div className={l.lbar} aria-hidden="true">
              <span className={l.lb}>
                <Icon name="prev" size={14} />
                {sh.prev}
              </span>
              <span className={l.lb}>
                {sh.next}
                <Icon name="next" size={14} />
              </span>
              <span className={l.lb}>
                <Icon name="gauge" size={15} />
                0.75x
              </span>
              <span className={`${l.lb} ${l.lbOn}`}>EN</span>
              <span className={`${l.lb} ${l.lbOn}`}>VI</span>
              <span className={`${l.lb} ${l.lbOn}`}>
                <Icon name="loop" size={15} />
                {sh.loop}
              </span>
              <span className={`${l.lb} pt-mouse`}>
                <Icon name="autopause" size={15} />
                {sh.autoPause}
              </span>
            </div>
            <div className={l.paceNote}>
              <Pointer text={f.pace.note} />
            </div>
          </Tile>

          <Tile title={f.clips.title} body={f.clips.body}>
            <div className={l.clip}>
              <Thumb id={CLIP_DEMO.videoId}>
                <span className="tbadge bl">
                  <Icon name="clips" size={12} />
                  CLIP
                </span>
                <span className="tbadge br">{CLIP_DEMO.duration}</span>
              </Thumb>
            </div>
            <div className={l.clipTitle} lang="en">
              {CLIP_DEMO.title}
            </div>
            <div className="cap">{CLIP_DEMO.meta}</div>
          </Tile>

          <Tile title={f.ai.title} body={f.ai.body}>
            <div className={l.chat}>
              <div className={l.bubbleMe} lang="en">
                {AI_DEMO.question}
              </div>
              <div className={l.bubbleAi}>
                <div className={l.aiLabel}>
                  <Icon name="sparkle" size={14} />
                  {f.ai.label}
                </div>
                <p lang="vi">
                  {f.ai.answer[0]}
                  <b>{f.ai.answer[1]}</b>
                  {f.ai.answer[2]}
                  <b>{f.ai.answer[3]}</b>
                  {f.ai.answer[4]}
                </p>
              </div>
            </div>
          </Tile>

          <Tile title={f.flashcards.title} body={f.flashcards.body} span={3}>
            <div className={l.cards}>
              {FLASHCARDS.map((c) => (
                <div key={c.word} className={`${l.fcard} ${c.status === 'due' ? l.fcardDue : ''}`}>
                  <div className={l.fcardTop}>
                    <strong lang="en">{c.word}</strong>
                    <span className="lvl">{c.status === 'due' ? f.flashcards.due : c.status}</span>
                  </div>
                  <div className={l.fcardVi} lang="vi">
                    {c.vi}
                  </div>
                  <div className={l.fcardFrom} lang="en">
                    {c.from}
                  </div>
                </div>
              ))}
            </div>
          </Tile>
        </div>
      </div>
    </section>
  );
}

export function How({ t }: { t: Landing }) {
  const h = t.how;
  const fits = FIT_LABELS[t.locale];
  return (
    <section className={`${l.sec} ${l.alt}`} id="how" aria-labelledby="how-title">
      <div className={l.wrap}>
        <div className={l.center}>
          <div className={l.kick}>{h.kicker}</div>
          <h2 className={l.sh2} id="how-title">
            <Pointer text={h.title} />
          </h2>
        </div>
        <ol className={l.steps}>
          <li className={l.tile}>
            <span className={l.num}>1</span>
            <h3>{h.steps[0].title}</h3>
            <p>{h.steps[0].body}</p>
            <div className={l.dm}>
              <div className={l.fitList}>
                {FIT_DEMO.map((d) => (
                  <div key={d.videoId} className={l.fitRow}>
                    <Thumb id={d.videoId} className={l.fitThumb} />
                    <span className="lvl">{d.cefr}</span>
                    <span className={`fit ${d.fit === 'fit' ? l.fitFit : ''}`}>{fits[d.fit]}</span>
                  </div>
                ))}
              </div>
            </div>
          </li>
          <li className={l.tile}>
            <span className={l.num}>2</span>
            <h3>{h.steps[1].title}</h3>
            <p>
              <Pointer text={h.steps[1].body} />
            </p>
            <div className={l.dm}>
              <div className={l.demoLine} aria-hidden="true">
                <div>
                  {CLICK_DEMO.before}
                  <span className={l.hlSoft}>{CLICK_DEMO.word}</span>
                  {CLICK_DEMO.after}
                </div>
                <div>{CLICK_DEMO.vi}</div>
              </div>
            </div>
          </li>
          <li className={l.tile}>
            <span className={l.num}>3</span>
            <h3>{h.steps[2].title}</h3>
            <p>{h.steps[2].body}</p>
            <div className={l.dm}>
              <div className={l.flash} aria-hidden="true">
                <strong>{FLASH_DEMO.word}</strong>
                <div className="cap">{FLASH_DEMO.ipa}</div>
                <div className={l.flashBtns}>
                  <span className="btn tonal sm">{h.again}</span>
                  <span className="btn tonal sm">{h.hard}</span>
                  <span className="btn primary sm">{h.gotIt}</span>
                </div>
              </div>
            </div>
          </li>
        </ol>
      </div>
    </section>
  );
}

const LEVEL_FILL = [1, 1, 1, 0.45, 0];

export function Levels({ t }: { t: Landing }) {
  const v = t.levels;
  return (
    <section className={l.sec} id="levels" aria-labelledby="levels-title">
      <div className={l.wrap}>
        <div className={l.levelsHead}>
          <div>
            <div className={l.kick}>{v.kicker}</div>
            <h2 className={l.sh2} id="levels-title">
              <span>{v.title[0]}</span> <span>{v.title[1]}</span>
            </h2>
          </div>
          <p className={l.levelsLead}>{v.lead}</p>
        </div>
        <ul className={l.lvls}>
          {v.items.map((it) => {
            const you = it.code === 'B2';
            return (
              <li key={it.code} className={`${l.lv} ${you ? l.lvYou : ''}`}>
                <div className={l.lvCode}>{it.code}</div>
                <div>
                  <div className={l.lvName}>{it.name}</div>
                  <div className={l.lvBody}>{it.body}</div>
                </div>
                {you ? (
                  <span className={`lvl ${l.lvYouTag}`}>
                    <Icon name="check" size={12} strokeWidth={3} />
                    {v.you}
                  </span>
                ) : null}
              </li>
            );
          })}
        </ul>
        <div className={l.lvBar} aria-hidden="true">
          {LEVEL_FILL.map((f, i) => (
            <span key={i}>
              <i style={{ width: `${f * 100}%` }} />
            </span>
          ))}
        </div>
      </div>
    </section>
  );
}

export function Pricing({ t, appBase, apiBase }: { t: Landing; appBase: string; apiBase: string }) {
  const p = t.pricing;
  const [year, half] = p.premium.plans;
  const plan = (pl: typeof year | typeof half, checked: boolean) => (
    <label className={l.plan}>
      <input type="radio" name="plan" value={pl.label} defaultChecked={checked} />
      {/* Selection and focus rings via sibling selectors (no :has, for older Firefox / Safari). */}
      <span className={l.ring} aria-hidden="true" />
      {'save' in pl ? <span className={l.save}>{pl.save}</span> : null}
      <span className={l.planTop}>
        <span className={l.rad} />
        {pl.label}
      </span>
      <span className={l.planPrice} style={{ display: 'block' }}>
        {pl.price}
      </span>
      <span className="cap">{pl.perMonth}</span>
    </label>
  );
  const Item = ({ x }: { x: string }) => (
    <li className={l.li}>
      <span className={l.ck}>
        <Icon name="check" size={13} strokeWidth={3} />
      </span>
      {x}
    </li>
  );
  return (
    <section className={`${l.sec} ${l.alt}`} id="pricing" aria-labelledby="pricing-title">
      <div className={l.wrap}>
        <div className={l.center}>
          <div className={l.kick}>{p.kicker}</div>
          <h2 className={l.sh2} id="pricing-title">
            <span>{p.title[0]}</span> <span>{p.title[1]}</span>
          </h2>
        </div>
        <div className={l.priceGrid}>
          <div className={l.pcard}>
            <h3 className={l.pname}>{p.free.name}</h3>
            <div className={l.price}>
              <strong>{p.free.price}</strong>
              <span>{p.free.period}</span>
            </div>
            <p className={l.muted}>{p.free.blurb}</p>
            <a href={appBase} className={`btn ghost lg ${l.full}`}>
              {p.free.cta}
            </a>
            <ul className={l.list}>
              {p.free.items.map((x) => (
                <Item key={x} x={x} />
              ))}
            </ul>
          </div>
          <div className={`${l.pcard} ${l.pcardPro}`}>
            <span className={`lvl ${l.proBadge}`}>{p.premium.badge}</span>
            <h3 className={l.pname}>{p.premium.name}</h3>
            <fieldset className={l.plans}>
              <legend className="sr">{p.premium.plansLabel}</legend>
              {plan(year, true)}
              {plan(half, false)}
            </fieldset>
            <div className={l.trial}>
              <Check />
              <span>{p.premium.trial}</span>
            </div>
            <ul className={l.list} style={{ marginTop: 24 }}>
              {p.premium.items.map((x) => (
                <Item key={x} x={x} />
              ))}
            </ul>
            <div className={l.opens}>
              <strong>{p.premium.opensTitle}</strong>
              <p>{p.premium.opensBody}</p>
              <NotifyForm t={t.notify} locale={t.locale} source="pricing" apiBase={apiBase} />
            </div>
          </div>
        </div>
        <p className={l.priceNote}>{p.note}</p>
      </div>
    </section>
  );
}

export function Faq({ t, supportHref }: { t: Landing; supportHref: string }) {
  const q = t.faq;
  return (
    <section className={l.sec} id="faq" aria-labelledby="faq-title">
      <div className={l.wrap}>
        <div className={l.faqRow}>
          <div className={l.faqIntro}>
            <div className={l.kick}>{q.kicker}</div>
            <h2 className={l.sh2} id="faq-title">
              <span>{q.title[0]}</span> <span>{q.title[1]}</span>
            </h2>
            <p>{q.lead}</p>
            <a className={`btn tonal ${l.contact}`} href={supportHref}>
              <Icon name="mail" size={17} />
              {q.contact}
            </a>
          </div>
          <div className={l.faq}>
            {q.items.map((it, i) => (
              <details key={it.q} className={l.q} open={i === 0}>
                <summary>
                  <span>{it.q}</span>
                  <Icon name="chevDown" size={20} />
                </summary>
                <p>{it.a}</p>
              </details>
            ))}
          </div>
        </div>
      </div>
    </section>
  );
}

function StoreBadge({ kind, t, href }: { kind: 'ios' | 'android'; t: Landing['download']; href: string }) {
  const inner = (
    <>
      <Icon name={kind === 'ios' ? 'apple' : 'gplay'} size={26} />
      <span aria-hidden={href ? undefined : true}>
        <span className={l.badgeSmall} style={{ display: 'block' }}>
          {href ? (kind === 'ios' ? t.onAppStore : t.onGooglePlay) : t.soon}
        </span>
        <span className={l.badgeBig} style={{ display: 'block' }}>
          {kind === 'ios' ? t.appStore : t.googlePlay}
        </span>
      </span>
    </>
  );
  return href ? (
    <a className={l.badge} href={href} rel="noopener">
      {inner}
    </a>
  ) : (
    <span className={l.badge} role="img" aria-label={`${kind === 'ios' ? t.appStore : t.googlePlay}: ${t.soon}`}>
      {inner}
    </span>
  );
}

/** The download card's email field (the hero's "Notify me" focuses it). */
export const DOWNLOAD_EMAIL_ID = 'download-email';

export function Download({ t, apiBase, stores }: { t: Landing; apiBase: string; stores: { ios: string; android: string } }) {
  const d = t.download;
  return (
    <section className={l.download} id="download" aria-labelledby="download-title">
      <div className={l.wrap}>
        <div className={l.dl}>
          <div className={l.dlBody}>
            <Logo72 />
            <h2 className={l.sh2} id="download-title">
              {d.title}
            </h2>
            <p>{d.body}</p>
            <div className={l.badges}>
              <StoreBadge kind="ios" t={d} href={stores.ios} />
              <StoreBadge kind="android" t={d} href={stores.android} />
            </div>
            <NotifyForm t={t.notify} locale={t.locale} source="download" apiBase={apiBase} dark className={l.dlForm} inputId={DOWNLOAD_EMAIL_ID} />
            <div className={l.dlOnce}>{d.once}</div>
          </div>
          <div className={l.dlPhone}>
            {/* Desktop and tablet: the Watch screen; phones already saw it in the hero, so the Clips screen. */}
            <div className={l.dlWatch}>
              <PhoneShot t={t} alt={d.phoneAlt} />
            </div>
            <div className={l.dlClips}>
              <ClipsShot t={t} alt={d.clipsAlt} />
            </div>
          </div>
        </div>
      </div>
    </section>
  );
}

function Logo72() {
  return (
    <div style={{ display: 'flex' }}>
      <Logo size={72} title={null} />
    </div>
  );
}
