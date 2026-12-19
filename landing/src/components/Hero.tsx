import { Icon } from '@solotube/ui';
import type { Landing } from '@/content/landing';
import l from './Landing.module.css';
import { NotifyJump } from './NotifyJump';
import { Pointer } from './Pointer';
import { DOWNLOAD_EMAIL_ID } from './Sections';
import { PhoneShot } from './PhoneShots';
import { WatchShot } from './Shots';

export function Hero({ t, appBase }: { t: Landing; appBase: string }) {
  const h = t.hero;
  let host = appBase;
  try {
    host = new URL(appBase).host;
  } catch {
    // keep the raw value
  }
  return (
    <section className={l.hero} aria-labelledby="hero-title">
      <div className={l.glow} aria-hidden="true" />
      <div className={`${l.wrap} ${l.heroInner}`}>
        <span className={l.pill}>
          <b>{h.pillTag}</b>
          {h.pill}
          <Icon name="chevRight" size={14} />
        </span>
        <h1 className={l.disp} id="hero-title">
          {h.title}
        </h1>
        {h.titleVi ? (
          <p className={l.dispVi} lang="vi">
            {h.titleVi}
          </p>
        ) : null}
        <p className={l.lead}>
          <Pointer text={h.lead} />
        </p>
        <div className={l.ctas}>
          <a href={appBase} className="btn primary lg">
            {h.cta}
            <Icon name="arrowRight" size={18} />
          </a>
          <NotifyJump inputId={DOWNLOAD_EMAIL_ID} className="btn ghost lg">
            <Icon name="mail" size={18} />
            {h.notify}
          </NotifyJump>
        </div>
        <ul className={l.micro}>
          {h.micro.map((x) => (
            <li key={x}>
              <span>
                <Icon name="check" size={14} strokeWidth={2.6} />
                {x}
              </span>
            </li>
          ))}
        </ul>
        <div className={l.heroShot}>
          <WatchShot t={t} alt={h.shotAlt} host={host} />
        </div>
        <div className={l.heroPhone}>
          <PhoneShot t={t} alt={h.phoneAlt} framed={false} />
        </div>
      </div>
    </section>
  );
}
