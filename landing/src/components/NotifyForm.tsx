'use client';

import { Icon } from '@solotube/ui';
import { useId, useRef, useState, type FormEvent } from 'react';
import type { Landing, Locale } from '@/content/landing';
import { submitNotify, type NotifyResult, type NotifySource } from '@/lib/notify';
import l from './Landing.module.css';

/** "Notify me at launch": one email, sent to the Go API (nothing is sent on the preview site). */
export function NotifyForm({
  t,
  locale,
  source,
  apiBase,
  dark = false,
  className,
  inputId,
}: {
  t: Landing['notify'];
  locale: Locale;
  source: NotifySource;
  apiBase: string;
  /** On the always-dark download card. */
  dark?: boolean;
  className?: string;
  /** A fixed id for the email field, so other links can point at it. */
  inputId?: string;
}) {
  const id = useId();
  const fieldId = inputId ?? id;
  const [email, setEmail] = useState('');
  const [busy, setBusy] = useState(false);
  const input = useRef<HTMLInputElement>(null);
  const [result, setResult] = useState<NotifyResult | null>(null);

  const onSubmit = async (e: FormEvent) => {
    e.preventDefault();
    if (busy) return;
    setBusy(true);
    const r = await submitNotify(email, { apiBase, locale, source });
    setBusy(false);
    setResult(r);
    if (r === 'done') setEmail('');
    // Back to the field, so the visitor can fix the address right away.
    else if (r === 'invalid') input.current?.focus();
  };

  const message = result === null ? '' : t[result === 'done' ? 'done' : result];
  const tone = result === 'done' ? l.notifyOk : result === 'preview' ? l.notifyInfo : l.notifyErr;
  return (
    <form className={`${dark ? l.dark : ''} ${className ?? ''}`} onSubmit={onSubmit} noValidate>
      <div className={l.notify}>
        <label className={l.field} htmlFor={fieldId}>
          <Icon name="mail" size={17} />
          <span className="sr">{t.label}</span>
          <input
            ref={input}
            id={fieldId}
            type="email"
            inputMode="email"
            autoComplete="email"
            enterKeyHint="send"
            placeholder={t.placeholder}
            value={email}
            onChange={(e) => {
              setEmail(e.target.value);
              if (result !== null && result !== 'done') setResult(null);
            }}
            aria-invalid={result === 'invalid' || undefined}
            aria-describedby={message ? `${id}-msg` : undefined}
            required
          />
        </label>
        <button type="submit" className={`btn lg ${dark ? l.lightBtn : 'primary'}`} disabled={busy}>
          {busy ? t.sending : t.submit}
        </button>
      </div>
      <p id={`${id}-msg`} role="status" className={`${l.notifyMsg} ${tone}`}>
        {message}
      </p>
    </form>
  );
}
