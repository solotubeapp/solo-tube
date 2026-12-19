import { Wordmark } from '@solotube/ui';
import { homePath, type Landing } from '@/content/landing';
import l from './Landing.module.css';
import { LangSwitch } from './Nav';

/** Site footer, shared by the landing page and the legal pages. */
export function Footer({ t, appBase, supportEmail }: { t: Landing; appBase: string; supportEmail: string }) {
  const f = t.footer;
  const home = homePath(t.locale);
  const anchor = (id: string) => (home === '/' ? `/#${id}` : `${home}#${id}`);
  const cols: { h: string; links: [string, string][] }[] = [
    { h: f.product, links: [[f.links.features, anchor('features')], [f.links.pricing, anchor('pricing')], [f.links.faq, anchor('faq')], [f.links.open, appBase]] },
    { h: f.support, links: [[f.links.help, '/support'], [f.links.contact, `mailto:${supportEmail}`], [f.links.deleteAccount, '/delete-account']] },
    { h: f.legal, links: [[f.links.privacy, '/privacy'], [f.links.terms, '/terms']] },
  ];
  return (
    <footer className={l.foot}>
      <div className={l.wrap}>
        <div className={l.fcols}>
          <div className={l.fbrand}>
            <a href={home} aria-label="Solo Tube">
              <Wordmark size={32} fontSize={20} />
            </a>
            <p>{f.tagline}</p>
            <LangSwitch t={t} labels={['English', 'Tiếng Việt']} />
          </div>
          {cols.map((c) => (
            <nav key={c.h} aria-label={c.h}>
              <h2 className={l.fh}>{c.h}</h2>
              <ul className={l.fl}>
                {c.links.map(([label, href]) => (
                  <li key={href}>
                    <a href={href}>{label}</a>
                  </li>
                ))}
              </ul>
            </nav>
          ))}
        </div>
        <div className={l.fbottom}>
          <span>{f.rights}</span>
          <span>{f.disclaimer}</span>
        </div>
      </div>
    </footer>
  );
}
