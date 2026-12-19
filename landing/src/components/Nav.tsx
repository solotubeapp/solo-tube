'use client';

import { Icon, Wordmark } from '@solotube/ui';
import { useEffect, useRef, useState } from 'react';
import { homePath, sectionHref, type Landing } from '@/content/landing';
import l from './Landing.module.css';
import { ThemeToggle } from './ThemeToggle';

const SECTIONS = ['features', 'how', 'levels', 'pricing', 'faq'] as const;

/** EN / VI switch: links to the other language's landing page. */
export function LangSwitch({
  t,
  labels = ['EN', 'VI'],
  onFollow,
}: {
  t: Landing;
  labels?: [string, string];
  onFollow?: (e: React.MouseEvent<HTMLAnchorElement>) => void;
}) {
  return (
    <nav className={l.seg} aria-label={t.nav.language}>
      <a href={homePath('en')} hrefLang="en" lang="en" aria-current={t.locale === 'en' ? 'page' : undefined} onClick={onFollow}>
        {labels[0]}
      </a>
      <a href={homePath('vi')} hrefLang="vi" lang="vi" aria-current={t.locale === 'vi' ? 'page' : undefined} onClick={onFollow}>
        {labels[1]}
      </a>
    </nav>
  );
}

/** History entry pushed while the phone menu is open, so the Back button (Android) closes it. */
const MENU_STATE = 'solotube-menu';

/** Page navigation without a new history entry (a seam for tests: jsdom cannot navigate). */
export const pageNav = {
  replace: (url: string) => window.location.replace(url),
};

const FOCUSABLE = 'a[href], button:not([disabled]), input:not([disabled]), [tabindex]:not([tabindex="-1"])';

/** Keeps Tab and Shift+Tab inside the open menu sheet (it is a modal dialog). */
export function trapTab(e: KeyboardEvent, root: HTMLElement | null) {
  if (e.key !== 'Tab' || !root) return;
  const items = Array.from(root.querySelectorAll<HTMLElement>(FOCUSABLE));
  const first = items[0];
  const last = items[items.length - 1];
  if (!first || !last) return;
  const active = document.activeElement;
  if (e.shiftKey && (active === first || !root.contains(active))) {
    e.preventDefault();
    last.focus();
  } else if (!e.shiftKey && (active === last || !root.contains(active))) {
    e.preventDefault();
    first.focus();
  }
}

/** Sticky top bar: logo, section links, language, theme, "Open Solo Tube"; a menu sheet on phones. */
export function Nav({ t, appBase }: { t: Landing; appBase: string }) {
  const [open, setOpen] = useState(false);
  const menuBtn = useRef<HTMLButtonElement>(null);
  const closeBtn = useRef<HTMLButtonElement>(null);
  const panel = useRef<HTMLDivElement>(null);

  useEffect(() => {
    if (!open) return;
    const opener = menuBtn.current;
    closeBtn.current?.focus();
    // Back closes the sheet instead of leaving the page.
    window.history.pushState({ [MENU_STATE]: true }, '');
    const onPop = () => setOpen(false);
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') setOpen(false);
      else trapTab(e, panel.current);
    };
    window.addEventListener('popstate', onPop);
    document.addEventListener('keydown', onKey);
    const overflow = document.body.style.overflow;
    document.body.style.overflow = 'hidden';
    return () => {
      window.removeEventListener('popstate', onPop);
      document.removeEventListener('keydown', onKey);
      document.body.style.overflow = overflow;
      opener?.focus();
      // Closed with the close button, Escape or the scrim: drop the entry pushed above.
      // Going back to a #section entry resets focus to the page after popstate, so focus
      // the menu button again on the next frame.
      if (window.history.state?.[MENU_STATE]) {
        window.addEventListener('popstate', () => requestAnimationFrame(() => opener?.focus()), { once: true });
        window.history.back();
      }
    };
  }, [open]);

  /**
   * A link in the sheet (section or language): replaces the sheet's history entry with the target, so
   * Back after following it returns to where the visitor was, not to an empty menu entry.
   */
  const follow = (e: React.MouseEvent<HTMLAnchorElement>) => {
    const href = e.currentTarget.getAttribute('href') as string;
    const url = new URL(href, window.location.href);
    e.preventDefault();
    if (url.pathname === window.location.pathname) {
      window.history.replaceState(null, '', url.href);
      setOpen(false);
      // After the sheet has closed and the page scroll lock is gone.
      requestAnimationFrame(() => document.getElementById(url.hash.slice(1))?.scrollIntoView());
    } else {
      pageNav.replace(url.href);
    }
  };

  const links = (inSheet: boolean) =>
    SECTIONS.map((id) => (
      <a key={id} href={sectionHref(t.locale, id)} onClick={inSheet ? follow : undefined}>
        {t.nav.links[id]}
      </a>
    ));

  return (
    <header className={l.nav}>
      <a className={l.skip} href="#main">
        {t.nav.skip}
      </a>
      <div className={l.wrap}>
        <a className={l.home} href={homePath(t.locale)} aria-label="Solo Tube">
          <Wordmark size={32} fontSize={20} />
        </a>
        <nav className={l.navLinks} aria-label={t.nav.sections}>
          {links(false)}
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
          <div className={l.sheetPanel} ref={panel}>
            <div className={l.sheetHead}>
              <Wordmark size={28} fontSize={18} />
              <button ref={closeBtn} type="button" className="ibtn" aria-label={t.nav.closeMenu} onClick={() => setOpen(false)}>
                <Icon name="x" size={22} />
              </button>
            </div>
            <nav className={l.sheetLinks} aria-label={t.nav.sections}>
              {links(true)}
            </nav>
            <div className={l.sheetRow}>
              <LangSwitch t={t} onFollow={follow} />
              <ThemeToggle toDark={t.nav.toDark} toLight={t.nav.toLight} className={l.themeBtn} />
            </div>
            <a className={`btn primary lg ${l.sheetOpen}`} href={appBase}>
              {t.nav.open}
            </a>
          </div>
        </div>
      ) : null}
    </header>
  );
}
