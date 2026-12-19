'use client';

import { Icon, Logo } from '@solotube/ui';
import { useT } from '@/i18n';
import { landingPage } from '@/lib/public';
import { Dialog } from '@/components/ui/Dialog';

/**
 * Sign-in card. Accounts open together with the apps; until then the buttons are shown
 * but disabled, with a plain note that everything stays in this browser.
 */
export function SignInDialog({ onClose }: { onClose: () => void }) {
  const t = useT();
  const s = t.signin;
  return (
    <Dialog label={s.title} onClose={onClose} sheetOnPhone>
      <button
        type="button"
        className="ibtn s"
        style={{ position: 'absolute', right: 16, top: 16, color: 'var(--t2)' }}
        aria-label={t.common.close}
        onClick={onClose}
      >
        <Icon name="x" size={20} />
      </button>
      <div style={{ display: 'flex', justifyContent: 'center' }}>
        <Logo size={56} title={null} />
      </div>
      <h2 style={{ textAlign: 'center', fontSize: 24, fontWeight: 700, letterSpacing: -0.4, marginTop: 16 }}>{s.title}</h2>
      <p className="muted" style={{ textAlign: 'center', marginTop: 6, fontSize: 14, lineHeight: '20px' }}>
        {s.body}
      </p>
      <p
        role="note"
        style={{
          marginTop: 16,
          padding: '10px 12px',
          borderRadius: 12,
          background: 'var(--gsoft)',
          color: 'var(--gt)',
          fontSize: 13,
          lineHeight: '18px',
          fontWeight: 600,
        }}
      >
        {s.soon}
      </p>
      <div className="col" style={{ gap: 12, marginTop: 16 }}>
        <button type="button" disabled className="btn lg" style={{ background: '#FAFAFA', color: '#212121', boxShadow: 'inset 0 0 0 1px rgba(33,33,33,.16)' }}>
          <Icon name="google" size={20} />
          {s.google}
        </button>
        <button
          type="button"
          disabled
          className="btn lg"
          style={{ background: '#212121', color: '#FAFAFA', boxShadow: 'inset 0 0 0 1px rgba(255,255,255,.12)' }}
        >
          <Icon name="apple" size={20} />
          {s.apple}
        </button>
        <button type="button" disabled className="btn lg ghost">
          <Icon name="mail" size={20} />
          {s.email}
        </button>
      </div>
      <div className="col" style={{ gap: 8, marginTop: 24, padding: 16, borderRadius: 14, background: 'var(--bg)' }}>
        {s.perks.map((p) => (
          <div key={p} className="row" style={{ gap: 10, fontSize: 13 }}>
            <span style={{ color: 'var(--gt)' }}>
              <Icon name="check" size={16} strokeWidth={2.6} />
            </span>
            {p}
          </div>
        ))}
      </div>
      <p className="cap" style={{ textAlign: 'center', marginTop: 16, lineHeight: '18px' }}>
        {s.legal[0]}{' '}
        <a href={landingPage('/terms')} style={{ textDecoration: 'underline' }}>
          {s.legal[1]}
        </a>{' '}
        {s.legal[2]}{' '}
        <a href={landingPage('/privacy')} style={{ textDecoration: 'underline' }}>
          {s.legal[3]}
        </a>
        .
        <br />
        {s.free}
      </p>
    </Dialog>
  );
}
