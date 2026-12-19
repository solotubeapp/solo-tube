'use client';

import { Icon } from '@solotube/ui';
import { useEffect, useId, useState, type FormEvent } from 'react';
import { useLocale, useT } from '@/i18n';
import type { Library } from '@/lib/data/library';
import { submitNotify, type NotifyResult } from '@/lib/notify';
import { PUBLIC } from '@/lib/public';
import { AppShell } from '@/components/shell/AppShell';
import p from './Premium.module.css';

type Plan = 'year' | 'half';

/**
 * Premium before launch: what it adds, the two plans (bought in the app; the choice
 * here only shows the price), "Notify me at launch", and Free vs Premium.
 */
export function PremiumView({ library }: { library: Library }) {
  const t = useT();
  const [plan, setPlan] = useState<Plan>('year');
  const formId = useId();
  // Phones: the fixed "Notify me" bar steps aside while the form itself is on screen, so it
  // never covers the email field.
  const [formShown, setFormShown] = useState(false);
  useEffect(() => {
    const form = document.getElementById(formId)!;
    const io = new IntersectionObserver(([e]) => setFormShown(e!.isIntersecting));
    io.observe(form);
    return () => io.disconnect();
  }, [formId]);
  return (
    <AppShell active="premium" channels={library.channels} focus>
      <div className={p.page}>
        <div className={p.hero}>
          <div className={p.pitch}>
            <span className={`lvl ${p.badge}`}>
              <Icon name="sparkle" size={13} />
              {t.premium.badge}
            </span>
            <h1 className={p.h1}>{t.premium.heading}</h1>
            {(
              [
                [t.premium.benefits, p.long],
                [t.premium.benefitsShort, p.short],
              ] as const
            ).map(([list, cls]) => (
              <ul key={cls} className={`${p.benefits} ${cls}`}>
                {list.map((b) => (
                  <li key={b}>
                    <span className={p.tick}>
                      <Icon name="check" size={14} strokeWidth={3} />
                    </span>
                    {b}
                  </li>
                ))}
              </ul>
            ))}
            <p className={`cap ${p.freeNote}`}>{t.premium.freeNote}</p>
          </div>
          <div className={p.buy}>
            <fieldset className={p.plans}>
              <legend className="sr">{t.premium.choose}</legend>
              {(['year', 'half'] as const).map((k) => {
                const pl = t.premium.plans[k];
                return (
                  <label key={k} className={`${p.plan} ${plan === k ? p.sel : ''}`}>
                    <input type="radio" name="plan" value={k} checked={plan === k} onChange={() => setPlan(k)} className="sr" />
                    {pl.badge && <span className={p.save}>{pl.badge}</span>}
                    <span className={p.planName}>
                      <span className={p.rad} aria-hidden="true" />
                      {pl.name}
                    </span>
                    <span className={p.price}>{pl.price}</span>
                    <span className="muted">{pl.per}</span>
                  </label>
                );
              })}
            </fieldset>
            <div className={`cap ${p.trial}`}>
              <Icon name="check" size={15} strokeWidth={2.6} />
              <span>{t.premium.trial}</span>
            </div>
            <NotifyBox formId={formId} />
          </div>
        </div>

        <h2 className={`h2 ${p.compareT}`}>{t.premium.compare}</h2>
        <div className={`card ${p.tableBox}`}>
          <table className={p.table}>
            <thead>
              <tr>
                <th scope="col">{t.premium.cols.feature}</th>
                <th scope="col">{t.premium.cols.free}</th>
                <th scope="col" className={p.gt}>
                  {t.premium.cols.premium}
                </th>
              </tr>
            </thead>
            <tbody>
              {t.premium.rows.map(([f, free, prem]) => (
                <tr key={f}>
                  <th scope="row">{f}</th>
                  <td className="muted">{free}</td>
                  <td>
                    <span className={p.yes}>
                      <Icon name="check" size={16} strokeWidth={2.6} />
                      {prem}
                    </span>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>

        {/* Phones: the button stays at the bottom of the screen. */}
        <div className={`${p.mBar} ${formShown ? p.mBarAway : ''}`}>
          <button type="submit" form={formId} className="btn primary lg">
            <Icon name="mail" size={18} />
            {t.premium.notify}
          </button>
          <div className="cap">{t.premium.freeWorks}</div>
        </div>
      </div>
    </AppShell>
  );
}

/** "Notify me at launch": one email, sent to the Go API (nothing is sent on the preview site). */
function NotifyBox({ formId }: { formId: string }) {
  const t = useT();
  const locale = useLocale();
  const [email, setEmail] = useState('');
  const [busy, setBusy] = useState(false);
  const [result, setResult] = useState<NotifyResult | null>(null);
  const fieldId = `${formId}-email`;

  const onSubmit = async (e: FormEvent) => {
    e.preventDefault();
    if (busy) return;
    setBusy(true);
    const r = await submitNotify(email, { apiBase: PUBLIC.apiBase, locale });
    setBusy(false);
    setResult(r);
    if (r === 'done') setEmail('');
    // Sent from the button at the top too: bring the box (and its message) into view to fix it.
    if (r === 'invalid') document.getElementById(fieldId)!.focus();
  };

  const message = result && t.premium[result];
  return (
    <form id={formId} className={`card ${p.notify}`} onSubmit={onSubmit} noValidate>
      <div className={p.opens}>
        <Icon name="phone" size={22} />
        <div>
          <div style={{ fontWeight: 700 }}>{t.premium.opens}</div>
          <div className="muted">{t.premium.opensBody}</div>
        </div>
      </div>
      <div className={p.row}>
        <label className={p.field} htmlFor={fieldId}>
          <Icon name="mail" size={18} />
          <span className="sr">{t.premium.emailLabel}</span>
          <input
            className="noring"
            id={fieldId}
            type="email"
            inputMode="email"
            autoComplete="email"
            enterKeyHint="send"
            placeholder={t.premium.placeholder}
            value={email}
            onChange={(e) => {
              setEmail(e.target.value);
              if (result !== 'done') setResult(null);
            }}
            aria-invalid={result === 'invalid' || undefined}
            aria-describedby={`${formId}-msg`}
            required
          />
        </label>
        <button type="submit" className={`btn primary lg ${p.inlineBtn}`} disabled={busy}>
          {busy ? t.premium.sending : t.premium.notify}
        </button>
      </div>
      <p id={`${formId}-msg`} role="status" className={`cap ${result === 'done' ? p.ok : result === 'preview' ? '' : result ? p.err : ''}`}>
        {message || t.premium.oneEmail}
      </p>
    </form>
  );
}
