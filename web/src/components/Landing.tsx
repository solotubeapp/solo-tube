import type { ReactNode } from 'react';
import { config } from '@/lib/config';
import type { FeatureKey, Landing as LandingCopy } from '@/content/landing';
import type { VideoCard as Video } from '@/lib/types';
import { HeroDemo } from './HeroDemo';
import demo from '@/content/demo.json';
import {
  IconArrowRight,
  IconArrowUpRight,
  IconBookmark,
  IconCards,
  IconCheck,
  IconChevronDown,
  IconClips,
  IconDictation,
  IconFlame,
  IconReplay,
  IconSpark,
  IconSpeaker,
  IconTap,
} from './Icons';
import { LogoMark } from './Logo';
import { StoreBadges } from './StoreBadges';
import { VideoCard } from './VideoCard';
import styles from './Landing.module.css';

const FEATURE_ICONS: Record<FeatureKey, ReactNode> = {
  tap: <IconTap />,
  flashcards: <IconCards />,
  dictation: <IconDictation />,
  clips: <IconClips />,
  explain: <IconSpark />,
  streak: <IconFlame />,
};

const CREATORS = ['Veritasium', 'TED-Ed', 'Marques Brownlee', 'CNBC International', 'Ali Abdaal'];

export function Landing({ t, videos }: { t: LandingCopy; videos: Video[] }) {
  return (
    <main id="main">
      <Hero t={t} />
      <Creators t={t} />
      <Features t={t} />
      <How t={t} />
      <Levels t={t} />
      {videos.length > 0 ? <Videos t={t} videos={videos} /> : null}
      <Pricing t={t} />
      <Faq t={t} />
      <FinalCta t={t} />
    </main>
  );
}

function Hero({ t }: { t: LandingCopy }) {
  return (
    <section className={styles.hero} aria-labelledby="hero-title">
      <div className={styles.heroGlow} aria-hidden="true" />
      <div className={`container ${styles.heroGrid}`}>
        <div className={styles.heroCopy}>
          <p className={styles.heroEyebrow}>
            <span className={styles.dotEn} aria-hidden="true" />
            <span className={styles.dotVi} aria-hidden="true" />
            {t.hero.eyebrow}
          </p>
          <h1 id="hero-title" className={styles.heroTitle}>
            {t.hero.title} <span className={styles.heroAccent}>{t.hero.titleAccent}</span>
          </h1>
          <p className={styles.heroSub}>{t.hero.subtitle}</p>
          <div className={styles.heroCtas}>
            <a className="btn btn-primary" href={config.appBase}>
              {t.hero.primary}
              <IconArrowRight size={18} />
            </a>
            <a className="btn btn-ghost" href="#how">
              {t.hero.secondary}
            </a>
          </div>
          <StoreBadges t={t.stores} />
          <p className={styles.heroNote}>{t.hero.note}</p>
        </div>
        <div className={styles.heroDemo}>
          <HeroDemo t={t.demo} />
        </div>
      </div>
    </section>
  );
}

function Creators({ t }: { t: LandingCopy }) {
  return (
    <section className={styles.creators} aria-label={t.channels.label}>
      <div className={`container ${styles.creatorsInner}`}>
        <p>{t.channels.label}</p>
        <ul>
          {CREATORS.map((c) => (
            <li key={c}>{c}</li>
          ))}
        </ul>
      </div>
    </section>
  );
}

function Features({ t }: { t: LandingCopy }) {
  const f = t.features.items;
  const card = (key: FeatureKey, visual: ReactNode, className = '') => (
    <article className={`${styles.feature} ${className}`}>
      <div className={styles.featureText}>
        <span className={styles.featureIcon}>{FEATURE_ICONS[key]}</span>
        <h3>{f[key].title}</h3>
        <p>{f[key].body}</p>
      </div>
      <div className={styles.featureVisual} aria-hidden="true">
        {visual}
      </div>
    </article>
  );
  return (
    <section id="features" className="section" aria-labelledby="features-title">
      <div className="container">
        <header className="section-head">
          <p className="eyebrow">{t.features.eyebrow}</p>
          <h2 id="features-title" className="section-title">
            {t.features.title}
          </h2>
          <p className="section-sub">{t.features.subtitle}</p>
        </header>
        <div className={styles.bento}>
          {card('tap', <TapMock />, styles.wide)}
          {card('flashcards', <FlashcardMock />)}
          {card('dictation', <DictationMock />)}
          {card('clips', <ClipsMock />)}
          {card('explain', <ExplainMock />)}
          {card('streak', <StreakMock />, styles.full)}
        </div>
      </div>
    </section>
  );
}

// Feature mocks redraw the app's own screens (design/wave2-screens): app copy is English,
// Vietnamese text is gold and smaller than the English it translates.

const WORD = demo.words.productivity;

function TapMock() {
  return (
    <div className={styles.tapMock}>
      <div className={styles.tapSubs}>
        <p className={styles.subEn}>
          does <mark>productivity</mark> actually mean to me
        </p>
        <p className={styles.subVi} lang="vi">
          năng suất thực sự có nghĩa gì với mình
        </p>
      </div>
      <div className={styles.sheet}>
        <div className={styles.sheetHead}>
          <div>
            <p className={styles.sheetWord}>{WORD.lemma}</p>
            <p className={styles.sheetIpa}>
              {WORD.ipa_us} · {WORD.pos}
            </p>
          </div>
          <span className={styles.roundBtn}>
            <IconSpeaker size={18} />
          </span>
        </div>
        <div className={styles.sheetVi}>
          <p className={styles.label}>Tiếng Việt</p>
          <p className={styles.sheetMeaning} lang="vi">
            {WORD.meaning}
          </p>
          <p className={styles.sheetDef} lang="vi">
            {WORD.definition}
          </p>
        </div>
        <div className={styles.sheetActions}>
          <span className={styles.btnLight}>
            <IconBookmark size={16} /> Save word
          </span>
          <span className={styles.btnDark}>
            <IconSpark size={16} /> AI explain
          </span>
        </div>
      </div>
    </div>
  );
}

function FlashcardMock() {
  return (
    <div className={styles.flashMock}>
      <div className={styles.flashStage}>
        <div className={styles.flashGhost} />
        <div className={styles.flashCard}>
          <span className={styles.flashGot}>
            <IconCheck size={14} /> Got it
          </span>
          <div className={styles.flashBody}>
            <p className={styles.flashHead}>journey · noun</p>
            <p className={styles.flashMeaning} lang="vi">
              hành trình
            </p>
            <p className={styles.flashExample}>
              “It’s mostly about learning to enjoy the <b>journey</b>.”
            </p>
          </div>
          <p className={styles.flashFlip}>Tap to flip</p>
        </div>
      </div>
      <div className={styles.flashCounts}>
        <span className={styles.countAgain}>
          <b>1</b> Study again
        </span>
        <span className={styles.countGot}>
          Got it <b>2</b>
        </span>
      </div>
    </div>
  );
}

function DictationMock() {
  return (
    <div className={styles.dictMock}>
      <div className={styles.dictPlayer}>
        <span className={styles.dictSpeaker}>
          <IconSpeaker size={22} />
        </span>
        <span className={styles.chip}>0.75x</span>
        <span className={styles.chip}>
          <IconReplay size={13} /> Replay
        </span>
      </div>
      <p className={styles.label}>Your answer</p>
      <p className={styles.dictAnswer}>
        <span className={styles.ok}>about learning to</span> <span className={styles.bad}>enjoying</span> <span className={styles.ok}>enjoy</span>{' '}
        <span className={styles.ok}>the journey</span>
      </p>
      <p className={styles.dictResult}>
        <IconCheck size={16} />
        <span>
          <b>5 of 6 words right.</b> “enjoy” here means{' '}
          <span className={styles.vi} lang="vi">
            tận hưởng
          </span>
          .
        </span>
      </p>
    </div>
  );
}

function ClipsMock() {
  return (
    <div className={styles.clipsMock}>
      <div className={styles.clipFrame}>
        <span className={styles.clipSun} />
        <span className={styles.clipHill} />
        <span className={styles.clipBadge}>Clip · 0:18 / 0:42</span>
        <span className={styles.clipProgress}>
          <i />
        </span>
      </div>
      <div className={styles.clipSubs}>
        <p className={styles.clipDim}>and the main insight that I’ve realized</p>
        <p className={styles.clipEn}>
          It’s mostly about learning to enjoy the <span className={styles.dotted}>journey</span>.
        </p>
        <p className={styles.clipVi} lang="vi">
          Chủ yếu là học cách tận hưởng hành trình.
        </p>
      </div>
    </div>
  );
}

function ExplainMock() {
  return (
    <div className={styles.explainMock}>
      <p className={styles.explainHead}>
        <IconSpark size={18} /> AI explain
      </p>
      <p className={styles.explainQuote}>“Productivity kind of just takes care of itself.”</p>
      <p className={styles.explainBody} lang="vi">
        <b>takes care of itself</b>: tự nó ổn thỏa, không cần mình phải lo. Ví dụ: <span className={styles.vi}>The problem took care of itself.</span>
      </p>
      <span className={styles.explainChip}>Give me 2 more examples</span>
      <p className={styles.explainInput}>Ask anything about this sentence</p>
    </div>
  );
}

function StreakMock() {
  // One week of the app's streak calendar: done days gold, today (12) outlined.
  const days = [8, 9, 10, 11, 12, 13, 14];
  return (
    <div className={styles.streakMock}>
      <div className={styles.streakHero}>
        <IconFlame size={30} />
        <p>
          <b>7</b> day streak
        </p>
      </div>
      <ol className={styles.week}>
        {days.map((d) => (
          <li key={d} className={d < 12 ? styles.dayDone : d === 12 ? styles.dayToday : ''}>
            {d}
          </li>
        ))}
      </ol>
      <dl className={styles.stats}>
        <div>
          <dt>Best streak</dt>
          <dd>21 days</dd>
        </div>
        <div>
          <dt>This month</dt>
          <dd>10 of 12 days</dd>
        </div>
      </dl>
    </div>
  );
}

function How({ t }: { t: LandingCopy }) {
  return (
    <section id="how" className="section section-alt" aria-labelledby="how-title">
      <div className="container">
        <header className="section-head center">
          <p className="eyebrow">{t.how.eyebrow}</p>
          <h2 id="how-title" className="section-title">
            {t.how.title}
          </h2>
        </header>
        <ol className={styles.steps}>
          {t.how.steps.map((s, i) => (
            <li key={s.title} className={styles.step}>
              <span className={styles.stepNum} aria-hidden="true">
                {String(i + 1).padStart(2, '0')}
              </span>
              <h3>{s.title}</h3>
              <p>{s.body}</p>
            </li>
          ))}
        </ol>
      </div>
    </section>
  );
}

function Levels({ t }: { t: LandingCopy }) {
  return (
    <section id="levels" className="section" aria-labelledby="levels-title">
      <div className="container">
        <header className="section-head">
          <p className="eyebrow">{t.levels.eyebrow}</p>
          <h2 id="levels-title" className="section-title">
            {t.levels.title}
          </h2>
          <p className="section-sub">{t.levels.subtitle}</p>
        </header>
        <ol className={styles.levels}>
          {t.levels.items.map((l, i) => (
            <li key={l.code} className={styles.level}>
              <span className={styles.meter} aria-hidden="true">
                {Array.from({ length: 6 }, (_, k) => (
                  <i key={k} className={k <= i ? styles.meterOn : undefined} />
                ))}
              </span>
              <span className={styles.levelCode}>{l.code}</span>
              <h3>{l.name}</h3>
              <p>{l.body}</p>
            </li>
          ))}
        </ol>
      </div>
    </section>
  );
}

function Videos({ t, videos }: { t: LandingCopy; videos: Video[] }) {
  return (
    <section id="videos" className="section section-alt" aria-labelledby="videos-title">
      <div className="container">
        <header className="section-head">
          <p className="eyebrow">{t.videos.eyebrow}</p>
          <h2 id="videos-title" className="section-title">
            {t.videos.title}
          </h2>
          <p className="section-sub">{t.videos.subtitle}</p>
        </header>
        <div className={styles.videoGrid}>
          {videos.map((v) => (
            <VideoCard key={v.id} video={v} />
          ))}
        </div>
        <p className={styles.videosMore}>
          <a className="btn btn-ghost" href={config.appBase}>
            {t.videos.all}
            <IconArrowUpRight size={18} />
          </a>
        </p>
      </div>
    </section>
  );
}

function Pricing({ t }: { t: LandingCopy }) {
  const p = t.pricing;
  return (
    <section id="pricing" className="section" aria-labelledby="pricing-title">
      <div className="container">
        <header className="section-head center">
          <p className="eyebrow">{p.eyebrow}</p>
          <h2 id="pricing-title" className="section-title">
            {p.title}
          </h2>
          <p className="section-sub">{p.subtitle}</p>
        </header>

        <div className={styles.plans}>
          <article className={styles.plan}>
            <h3 className={styles.planName}>{p.free.name}</h3>
            <p className={styles.planPrice}>
              <span>{p.free.price}</span> <small>/ {p.free.period}</small>
            </p>
            <p className={styles.planBlurb}>{p.free.blurb}</p>
            <ul className={styles.planList}>
              {p.rows.slice(0, 6).map((r) => (
                <li key={r.feature}>
                  <IconCheck size={18} />
                  <span>
                    {r.feature}: <b>{r.free}</b>
                  </span>
                </li>
              ))}
            </ul>
            <a className={`btn btn-ghost ${styles.planCta}`} href={config.appBase}>
              {p.free.cta}
            </a>
          </article>

          <article className={`${styles.plan} ${styles.planPremium}`}>
            <div className={styles.planTop}>
              <h3 className={styles.planName}>
                <LogoMark size={22} id="prem" /> {p.premium.name}
              </h3>
              <span className="badge">{p.premium.trial}</span>
            </div>
            <p className={styles.planBlurb}>{p.premium.blurb}</p>
            <ul className={styles.planOptions}>
              {p.plans.map((plan) => (
                <li key={plan.label} className={plan.save ? styles.optionBest : styles.option}>
                  <span className={styles.optionLabel}>
                    {plan.label}
                    {plan.save ? <span className={styles.save}>{plan.save}</span> : null}
                  </span>
                  <span className={styles.optionPrice}>{plan.price}</span>
                  <span className={styles.optionPer}>{plan.perMonth}</span>
                </li>
              ))}
            </ul>
            <ul className={styles.planList}>
              {p.rows.slice(1, 7).map((r) => (
                <li key={r.feature}>
                  <IconCheck size={18} />
                  <span>
                    {r.feature}: <b>{r.premium}</b>
                  </span>
                </li>
              ))}
            </ul>
            <StoreBadges t={t.stores} compact />
          </article>
        </div>

        <div className={styles.tableWrap}>
          <table className={styles.table}>
            <caption>{p.tableTitle}</caption>
            <thead>
              <tr>
                <th scope="col">{p.columns.feature}</th>
                <th scope="col">{p.columns.free}</th>
                <th scope="col">{p.columns.premium}</th>
              </tr>
            </thead>
            <tbody>
              {p.rows.map((r) => (
                <tr key={r.feature}>
                  <th scope="row">{r.feature}</th>
                  <td>{r.free}</td>
                  <td>{r.premium}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <p className={styles.pricingNote}>{p.note}</p>
      </div>
    </section>
  );
}

function Faq({ t }: { t: LandingCopy }) {
  return (
    <section id="faq" className="section section-alt" aria-labelledby="faq-title">
      <div className={`container ${styles.faqGrid}`}>
        <header className="section-head">
          <p className="eyebrow">{t.faq.eyebrow}</p>
          <h2 id="faq-title" className="section-title">
            {t.faq.title}
          </h2>
        </header>
        <div className={styles.faq}>
          {t.faq.items.map((item) => (
            <details key={item.q} className={styles.qa}>
              <summary>
                <span>{item.q}</span>
                <IconChevronDown size={20} className={styles.chev} />
              </summary>
              <p>{item.a}</p>
            </details>
          ))}
        </div>
      </div>
    </section>
  );
}

function FinalCta({ t }: { t: LandingCopy }) {
  return (
    <section className="section" aria-labelledby="cta-title">
      <div className="container">
        <div className={styles.ctaPanel}>
          <LogoMark size={64} id="cta" />
          <h2 id="cta-title">{t.cta.title}</h2>
          <p>{t.cta.subtitle}</p>
          <a className="btn btn-primary" href={config.appBase}>
            {t.cta.primary}
            <IconArrowRight size={18} />
          </a>
          <StoreBadges t={t.stores} />
        </div>
      </div>
    </section>
  );
}
