import { Wordmark } from '@solotube/ui';
import { homePath, sectionHref, type Landing } from '@/content/landing';
import l from './Landing.module.css';
import { LangSwitch } from './Nav';

/** Site footer, shared by the landing page and the legal pages. */
export function Footer({ t, appBase, supportEmail }: { t: Landing; appBase: string; supportEmail: string }) {
  const f = t.footer;
  const home = homePath(t.locale);
  const en = f.inEnglish;
  const cols: { h: string; links: [string, string, boolean?][] }[] = [
    {
      h: f.product,
      links: [
        [f.links.features, sectionHref(t.locale, 'features')],
        [f.links.pricing, sectionHref(t.locale, 'pricing')],
        [f.links.faq, sectionHref(t.locale, 'faq')],
        [f.links.open, appBase],
      ],
    },
    { h: f.support, links: [[f.links.help, '/support', true], [f.links.contact, `mailto:${supportEmail}`], [f.links.deleteAccount, '/delete-account', true]] },
    { h: f.legal, links: [[f.links.privacy, '/privacy', true], [f.links.terms, '/terms', true]] },
  ];
  return (
    <footer className={l.foot}>
      <div className={l.wrap}>
        <div className={l.fcols}>
          <div className={l.fbrand}>
            <a className={l.home} href={home} aria-label="Solo Tube">
              <Wordmark size={32} fontSize={20} />
            </a>
            <p>{f.tagline}</p>
            <LangSwitch t={t} labels={['English', 'Tiếng Việt']} />
          </div>
          {cols.map((c) => (
            <nav key={c.h} aria-label={c.h}>
              <h2 className={l.fh}>{c.h}</h2>
              <ul className={l.fl}>
                {c.links.map(([label, href, english]) => (
                  <li key={href}>
                    <a href={href} hrefLang={english && en ? 'en' : undefined}>
                      <span>
                        {label}
                        {english && en ? (
                          <>
                            {' '}
                            <span className={l.nowrap}>{en}</span>
                          </>
                        ) : null}
                      </span>
                    </a>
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
