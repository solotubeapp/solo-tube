'use client';

import { Icon, applyTheme, useTheme, type Theme } from '@solotube/ui';
import Link from 'next/link';
import { useState, useSyncExternalStore, type ReactNode } from 'react';
import { LANG_KEY, useLocale, useT, type Locale } from '@/i18n';
import type { Library } from '@/lib/data/library';
import { PICKABLE } from '@/lib/level';
import { SPEEDS } from '@/lib/player/rules';
import { landingPage } from '@/lib/public';
import { setSettings, type Settings } from '@/lib/store/learner';
import { learnerStore, noSubscribe, useLearner } from '@/lib/store/store';
import { AppShell } from '@/components/shell/AppShell';
import { useToast } from '@/components/ui/Toast';
import { Confirm } from './LibraryViews';
import x from './Settings.module.css';

const onClient = () => true;
const onServer = () => false;
const selectSettings = (s: { settings: Settings }) => s.settings;
const set = (patch: Partial<Settings>) => learnerStore().update((s) => setSettings(s, patch));

function Section({ title, children }: { title: string; children: ReactNode }) {
  return (
    <section className={x.section} aria-label={title}>
      <h2 className="over">{title}</h2>
      <div className={`card ${x.card}`}>{children}</div>
    </section>
  );
}

/** A setting with an on/off switch. */
function Toggle({ label, hint, on, onChange }: { label: string; hint?: string; on: boolean; onChange: (on: boolean) => void }) {
  return (
    <label className={x.row}>
      <span className="grow">
        <span className={x.label}>{label}</span>
        {hint && <span className="cap">{hint}</span>}
      </span>
      <input type="checkbox" role="switch" className={x.switch} checked={on} onChange={(e) => onChange(e.target.checked)} />
    </label>
  );
}

/** Two to four choices side by side. */
function Segmented<T extends string>({
  label,
  value,
  options,
  onChange,
}: {
  label: string;
  value: T;
  options: readonly [T, string][];
  onChange: (v: T) => void;
}) {
  return (
    <div className={x.row}>
      <span className={`grow ${x.label}`}>{label}</span>
      <div className={x.seg} role="radiogroup" aria-label={label}>
        {options.map(([v, text]) => (
          <button key={v} type="button" role="radio" className="hit" aria-checked={v === value} onClick={() => onChange(v)}>
            {text}
          </button>
        ))}
      </div>
    </div>
  );
}

/** Remembers the picked language, so opening the site again starts in it (see langRedirectScript). */
function pickLang(l: Locale) {
  try {
    localStorage.setItem(LANG_KEY, l);
  } catch {
    // Storage off (private mode): the pick lasts for this visit only.
  }
}

/** Settings: level, subtitles and playback, theme, language, this browser's data, links. */
export function SettingsView({ library }: { library: Library }) {
  const t = useT();
  const ready = useSyncExternalStore(noSubscribe, onClient, onServer);
  return (
    <AppShell active="settings" channels={library.channels}>
      <div className={x.page}>
        <h1 className={x.h1}>{t.settings.title}</h1>
        {ready ? <Body /> : <div className={`sk ${x.skel}`} role="status" aria-label={t.common.loading} />}
      </div>
    </AppShell>
  );
}

function Body() {
  const t = useT();
  const locale = useLocale();
  const toast = useToast();
  const theme = useTheme();
  const s = useLearner(selectSettings);
  const [confirm, setConfirm] = useState(false);
  const legal = (path: string) => landingPage(locale === 'vi' ? `/vi${path}` : path);
  return (
    <>
      <Section title={t.settings.learning}>
        <div className={x.block}>
          <div className={x.label}>{t.settings.level}</div>
          <div className="cap">{t.settings.levelHint}</div>
          <div className={x.levels} role="radiogroup" aria-label={t.settings.level}>
            {PICKABLE.map((l) => (
              <button key={l} type="button" role="radio" aria-checked={s.level === l} onClick={() => set({ level: l, levelPicked: true })}>
                <span className="lvl">{l}</span>
                <span>{t.level.names[l]}</span>
              </button>
            ))}
          </div>
        </div>
      </Section>

      <Section title={t.settings.playback}>
        <Toggle label={t.settings.showEn} on={s.showEn} onChange={(showEn) => set({ showEn })} />
        <Toggle label={t.settings.showVi} on={s.showVi} onChange={(showVi) => set({ showVi })} />
        <label className={x.row}>
          <span className={`grow ${x.label}`}>{t.settings.speed}</span>
          <select className={x.select} value={String(s.rate)} onChange={(e) => set({ rate: Number(e.target.value) })}>
            {SPEEDS.map((r) => (
              <option key={r} value={String(r)}>
                {r}x
              </option>
            ))}
          </select>
        </label>
        <Toggle label={t.settings.autoPause} hint={t.settings.autoPauseHint} on={s.autoPause} onChange={(autoPause) => set({ autoPause })} />
        <Toggle label={t.settings.followAlong} on={s.followAlong} onChange={(followAlong) => set({ followAlong })} />
        <Toggle label={t.settings.autoplay} on={s.autoplay} onChange={(autoplay) => set({ autoplay })} />
      </Section>

      <Section title={t.settings.appearance}>
        <Segmented<Theme>
          label={t.settings.theme}
          value={theme}
          options={[
            ['dark', t.settings.dark],
            ['light', t.settings.light],
          ]}
          onChange={(v) => applyTheme(v)}
        />
        <div className={x.row}>
          <span className={`grow ${x.label}`}>{t.settings.language}</span>
          <div className={x.seg} role="group" aria-label={t.settings.language}>
            <Link href="/settings" className="hit" hrefLang="en" onClick={() => pickLang('en')} aria-current={locale === 'en' ? 'true' : undefined}>
              English
            </Link>
            <Link href="/vi/settings" className="hit" hrefLang="vi" onClick={() => pickLang('vi')} aria-current={locale === 'vi' ? 'true' : undefined}>
              Tiếng Việt
            </Link>
          </div>
        </div>
      </Section>

      <Section title={t.settings.data}>
        <div className={x.block}>
          <p className="muted">{t.settings.dataBody}</p>
          <button type="button" className={`btn ghost ${x.danger}`} onClick={() => setConfirm(true)}>
            <Icon name="trash" size={18} />
            {t.settings.clearAll}
          </button>
        </div>
      </Section>

      <Section title={t.settings.about}>
        {(
          [
            [t.settings.support, '/support'],
            [t.settings.terms, '/terms'],
            [t.settings.privacy, '/privacy'],
          ] as const
        ).map(([label, path]) => (
          <a key={path} href={legal(path)} className={x.row} target="_blank" rel="noopener">
            <span className={`grow ${x.label}`}>{label}</span>
            <Icon name="chevRight" size={18} />
          </a>
        ))}
      </Section>

      {confirm && (
        <Confirm
          title={t.settings.clearAllTitle}
          body={t.settings.clearAllBody}
          action={t.library.clear}
          onCancel={() => setConfirm(false)}
          onConfirm={() => {
            learnerStore().reset();
            setConfirm(false);
            toast({ text: t.settings.clearAllDone, icon: 'trash' });
          }}
        />
      )}
    </>
  );
}
