'use client';

import { Icon, Wordmark, type IconName } from '@solotube/ui';
import Link from 'next/link';
import { useRouter } from 'next/navigation';
import { useState, type FormEvent, type MouseEvent as ReactMouseEvent, type ReactNode } from 'react';
import { useHref, useT } from '@/i18n';
import type { ChannelSummary } from '@/lib/data/library';
import { dueCount, streak } from '@/lib/store/learner';
import { useLearner } from '@/lib/store/store';
import { useClock } from '@/lib/hooks/use-clock';
import { Avatar } from '@/components/cards/Avatar';
import { Dialog } from '@/components/ui/Dialog';
import { SignInDialog } from './SignInDialog';
import s from './Shell.module.css';

export type NavKey = 'home' | 'clips' | 'following' | 'words' | 'saved' | 'history' | 'library' | 'premium' | 'settings' | '';

interface Item {
  key: NavKey;
  icon: IconName;
  path: string;
  /** Kept on the icon rail. */
  rail?: boolean;
}

const MAIN: Item[] = [
  { key: 'home', icon: 'home', path: '/', rail: true },
  { key: 'clips', icon: 'clips', path: '/clips', rail: true },
  { key: 'following', icon: 'users', path: '/following', rail: true },
];
const LEARN: Item[] = [
  { key: 'words', icon: 'words', path: '/words', rail: true },
  { key: 'saved', icon: 'bookmark', path: '/saved' },
  { key: 'history', icon: 'history', path: '/history' },
  { key: 'library', icon: 'library', path: '/library', rail: true },
];

const LABEL: Record<Exclude<NavKey, ''>, keyof ReturnType<typeof useT>['shell']['nav']> = {
  home: 'home',
  clips: 'clips',
  following: 'following',
  words: 'words',
  saved: 'savedClips',
  history: 'history',
  library: 'library',
  premium: 'premium',
  settings: 'settings',
};

function SideNav({ active, channels, onNavigate }: { active: NavKey; channels: readonly ChannelSummary[]; onNavigate?: () => void }) {
  const t = useT();
  const href = useHref();
  const follows = useLearner((x) => x.follows);
  const due = useLearner((x) => dueCount(x, Date.now()));
  const followed = channels.filter((c) => follows.includes(c.id));
  const link = ({ key, icon, path, rail }: Item, badge?: string) => (
    <Link key={key} href={href(path)} className={`${s.nav} ${rail ? s.r : ''}`} aria-current={active === key ? 'page' : undefined} onClick={onNavigate}>
      <Icon name={icon} size={22} strokeWidth={active === key ? 2.2 : 1.8} />
      <span>{t.shell.nav[LABEL[key as Exclude<NavKey, ''>]]}</span>
      {badge && <span className={s.badge}>{badge}</span>}
    </Link>
  );
  return (
    <>
      {MAIN.map((i) => link(i))}
      <div className={s.sep} />
      <div className={s.sh}>{t.shell.nav.learning}</div>
      {LEARN.map((i) => link(i, i.key === 'words' && due > 0 ? t.shell.due(due) : undefined))}
      <div className={s.sep} />
      {followed.length > 0 && (
        <>
          <div className={s.sh}>{t.shell.nav.channels}</div>
          {followed.map((c) => (
            <Link key={c.id} href={href(`/channel/${c.id}`)} className={s.chn} onClick={onNavigate}>
              <Avatar name={c.title} src={c.thumbnailUrl} size={24} />
              <span className="clamp1">{c.title}</span>
            </Link>
          ))}
          <div className={s.sep} />
        </>
      )}
      {link({ key: 'premium', icon: 'crown', path: '/premium' })}
      {link({ key: 'settings', icon: 'settings', path: '/settings' })}
      {active !== 'premium' && (
        <Link href={href('/premium')} className={s.promo} onClick={onNavigate}>
          <div className={s.promoH}>
            <Icon name="sparkle" size={18} />
            {t.shell.promoTitle}
          </div>
          <div className="cap" style={{ marginTop: 4, lineHeight: '17px' }}>
            {t.shell.promoBody}
          </div>
        </Link>
      )}
    </>
  );
}

function SearchBox({ initial, autoFocus, onDone }: { initial: string; autoFocus?: boolean; onDone?: () => void }) {
  const t = useT();
  const href = useHref();
  const router = useRouter();
  const [q, setQ] = useState(initial);
  const submit = (e: FormEvent) => {
    e.preventDefault();
    const v = q.trim();
    if (!v) return;
    onDone?.();
    router.push(`${href('/search')}?q=${encodeURIComponent(v)}`);
  };
  return (
    <form role="search" className={s.sbox} onSubmit={submit}>
      <input
        className="noring"
        type="search"
        name="q"
        value={q}
        onChange={(e) => setQ(e.target.value)}
        placeholder={t.shell.searchPlaceholder}
        aria-label={t.shell.search}
        data-autofocus={autoFocus || undefined}
        enterKeyHint="search"
        autoComplete="off"
      />
      <button type="submit" className={s.go} aria-label={t.shell.search}>
        <Icon name="search" size={20} />
      </button>
    </form>
  );
}

function StreakChip() {
  const t = useT();
  const now = useClock();
  const n = useLearner((x) => streak(x, now));
  if (n < 1) return null;
  return (
    <span className={s.streak} role="img" aria-label={t.shell.streak(n)} title={t.shell.streak(n)}>
      <Icon name="flame" size={16} />
      {n}
    </span>
  );
}

/**
 * Page frame for every web-app screen. `mode="watch"` hides the sidebar at every width
 * (the menu opens a drawer), like YouTube's watch page.
 */
export function AppShell({
  active,
  channels,
  mode = 'browse',
  query = '',
  searchPage = false,
  focus = false,
  children,
}: {
  active: NavKey;
  channels: readonly ChannelSummary[];
  mode?: 'browse' | 'watch';
  query?: string;
  /** Phones: the top bar is Back + the search box (Search page). */
  searchPage?: boolean;
  /** Phones: a page of its own (Premium): only a close button on top, no tab bar. */
  focus?: boolean;
  children: ReactNode;
}) {
  const t = useT();
  const href = useHref();
  const router = useRouter();
  const [drawer, setDrawer] = useState(false);
  const [collapsed, setCollapsed] = useState(false);
  const [signIn, setSignIn] = useState(false);
  const [mSearch, setMSearch] = useState(false);

  const toggleMenu = () => {
    // Wide screens with a sidebar fold it to the icon rail; elsewhere the drawer opens.
    if (mode === 'browse' && window.matchMedia('(min-width: 1300px)').matches) setCollapsed((c) => !c);
    else setDrawer(true);
  };

  const signInButton = (cls: string) => (
    <button type="button" className={cls} onClick={() => setSignIn(true)}>
      <Icon name="users" size={18} />
      {t.common.signIn}
    </button>
  );

  // The logo on Home loads Home afresh (top of the page, all videos), as on YouTube.
  const onLogo = (e: ReactMouseEvent) => {
    if (active !== 'home') return;
    e.preventDefault();
    window.scrollTo(0, 0);
    window.location.reload();
  };

  return (
    <>
      <a className="skip" href="#main">
        {t.common.skip}
      </a>
      <div className={`${mode === 'watch' ? s.watchMode : ''} ${focus ? s.focus : ''} ${collapsed ? s.collapsed : ''}`}>
        <header className={s.top}>
          <div className={s.left}>
            <button type="button" className="ibtn" aria-label={t.shell.openMenu} onClick={toggleMenu} aria-expanded={drawer}>
              <Icon name="menu" size={22} />
            </button>
            <Link href={href('/')} aria-label="Solo Tube" onClick={onLogo}>
              <Wordmark size={28} fontSize={18} />
            </Link>
          </div>
          <div className={s.search}>
            <SearchBox key={query} initial={query} />
          </div>
          <div className={s.right}>
            <StreakChip />
            <Link href={href('/settings')} className="ibtn" aria-label={t.shell.settings} title={t.shell.settings}>
              <Icon name="settings" size={20} />
            </Link>
            {signInButton('btn ghost')}
          </div>
        </header>
        {focus ? (
          <header className={s.mTop} style={{ paddingLeft: 4 }}>
            <button
              type="button"
              className="ibtn"
              aria-label={t.common.close}
              onClick={() => (window.history.length > 1 ? router.back() : router.push(href('/')))}
            >
              <Icon name="x" size={22} />
            </button>
          </header>
        ) : searchPage ? (
          <header className={`${s.mTop} ${s.mTopSearch}`}>
            <button type="button" className="ibtn" aria-label={t.shell.back} onClick={() => router.back()}>
              <Icon name="chevLeft" size={24} />
            </button>
            <SearchBox key={query} initial={query} />
          </header>
        ) : (
          <header className={s.mTop}>
            <Link href={href('/')} aria-label="Solo Tube" className="grow" onClick={onLogo}>
              <Wordmark size={26} fontSize={17} />
            </Link>
            <StreakChip />
            <button type="button" className="ibtn" aria-label={t.shell.search} onClick={() => setMSearch(true)}>
              <Icon name="search" size={22} />
            </button>
            {signInButton('btn ghost sm')}
          </header>
        )}
        <div className={s.shell}>
          <aside className={`${s.side} ${s.shellSide}`} aria-label={t.shell.main}>
            <SideNav active={active} channels={channels} />
          </aside>
          <main id="main" className={s.main} tabIndex={-1}>
            {children}
          </main>
        </div>
        <nav className={s.mNav} aria-label={t.shell.main}>
          {(
            [
              ['home', 'home', '/'],
              ['clips', 'clips', '/clips'],
              ['words', 'words', '/words'],
              ['library', 'library', '/library'],
            ] as const
          ).map(([key, icon, path]) => (
            <Link key={key} href={href(path)} aria-current={active === key ? 'page' : undefined}>
              <Icon name={icon} size={24} strokeWidth={active === key ? 2.2 : 1.8} />
              {t.shell.nav[key]}
            </Link>
          ))}
        </nav>
      </div>
      {drawer && (
        <Dialog label={t.shell.menu} onClose={() => setDrawer(false)} bare className={s.drawer}>
          <div className={s.dh}>
            <button type="button" className="ibtn" aria-label={t.shell.closeMenu} onClick={() => setDrawer(false)}>
              <Icon name="x" size={22} />
            </button>
            <Wordmark size={28} fontSize={18} />
          </div>
          <nav className={s.side} aria-label={t.shell.main}>
            <SideNav active={active} channels={channels} onNavigate={() => setDrawer(false)} />
          </nav>
        </Dialog>
      )}
      {mSearch && (
        <Dialog label={t.shell.search} onClose={() => setMSearch(false)} bare className={s.mSearch}>
          <button type="button" className="ibtn" aria-label={t.shell.back} onClick={() => setMSearch(false)}>
            <Icon name="chevLeft" size={24} />
          </button>
          <SearchBox initial={query} autoFocus onDone={() => setMSearch(false)} />
        </Dialog>
      )}
      {signIn && <SignInDialog onClose={() => setSignIn(false)} />}
    </>
  );
}
