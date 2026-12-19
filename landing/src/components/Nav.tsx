'use client';

import { Icon, Wordmark } from '@solotube/ui';
import { useEffect, useRef, useState } from 'react';
import { homePath, type Landing } from '@/content/landing';
import l from './Landing.module.css';
import { ThemeToggle } from './ThemeToggle';

const SECTIONS = ['features', 'how', 'levels', 'pricing', 'faq'] as const;

/** EN / VI switch: links to the other language's landing page. */
export function LangSwitch({ t, labels = ['EN', 'VI'] }: { t: Landing; labels?: [string, string] }) {
  return (
    <nav className={l.seg} aria-label={t.nav.language}>
      <a href={homePath('en')} hrefLang="en" lang="en" aria-current={t.locale === 'en' ? 'page' : undefined}>
        {labels[0]}
      </a>
      <a href={homePath('vi')} hrefLang="vi" lang="vi" aria-current={t.locale === 'vi' ? 'page' : undefined}>
        {labels[1]}
      </a>
    </nav>
  );
}

/** Sticky top bar: logo, section links, language, theme, "Open Solo Tube"; a menu sheet on phones. */
export function Nav({ t, appBase }: { t: Landing; appBase: string }) {
  const [open, setOpen] = useState(false);
  const menuBtn = useRef<HTMLButtonElement>(null);
  const closeBtn = useRef<HTMLButtonElement>(null);

  useEffect(() => {
    if (!open) return;
    const opener = menuBtn.current;
    closeBtn.current?.focus();
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') setOpen(false);
    };
    document.addEventListener('keydown', onKey);
    const overflow = document.body.style.overflow;
    document.body.style.overflow = 'hidden';
    return () => {
      document.removeEventListener('keydown', onKey);
      document.body.style.overflow = overflow;
      opener?.focus();
    };
  }, [open]);

  const links = SECTIONS.map((id) => (
    <a key={id} href={`#${id}`} onClick={() => setOpen(false)}>
      {t.nav.links[id]}
    </a>
  ));

  return (
    <header className={l.nav}>
      <a className={l.skip} href="#main">
        {t.nav.skip}
      </a>
      <div className={l.wrap}>
        <a href={homePath(t.locale)} aria-label="Solo Tube">
          <Wordmark size={32} fontSize={20} />
        </a>
        <nav className={l.navLinks} aria-label="Solo Tube">
          {links}
        </nav>
        <div className={l.navEnd}>
          <LangSwitch t={t} />
          <ThemeToggle toDark={t.nav.toDark} toLight={t.nav.toLight} className={l.themeBtn} />
          <a className={`btn primary ${l.open}`} href={appBase}>
            <span className="hide-phone">{t.nav.open}</span>
            <span className="show-phone">{t.nav.openShort}</span>
            <Icon name="arrowRight" size={16} />
          </a>
          <button
            ref={menuBtn}
            type="button"
            className={`ibtn ${l.menuBtn}`}
            aria-label={t.nav.menu}
            aria-expanded={open}
            aria-controls="landing-menu"
            onClick={() => setOpen(true)}
          >
            <Icon name="menu" size={22} />
          </button>
        </div>
      </div>
      {open ? (
        <div className={l.sheet} id="landing-menu" role="dialog" aria-modal="true" aria-label={t.nav.menu}>
          <div className={l.sheetScrim} onClick={() => setOpen(false)} />
          <div className={l.sheetPanel}>
            <div className={l.sheetHead}>
              <Wordmark size={28} fontSize={18} />
              <button ref={closeBtn} type="button" className="ibtn" aria-label={t.nav.closeMenu} onClick={() => setOpen(false)}>
                <Icon name="x" size={22} />
              </button>
            </div>
            <nav className={l.sheetLinks} aria-label="Solo Tube">
              {links}
            </nav>
            <div className={l.sheetRow}>
              <LangSwitch t={t} />
              <ThemeToggle toDark={t.nav.toDark} toLight={t.nav.toLight} className={l.themeBtn} />
            </div>
          </div>
        </div>
      ) : null}
    </header>
  );
}
