/** Outcome of the "Notify me at launch" form. */
export type NotifyResult = 'done' | 'invalid' | 'failed' | 'preview';

/** Where the signup came from on the page (stored with it, for nothing but counting). */
export type NotifySource = 'hero' | 'pricing' | 'download';

// Deliberately simple: one @, a dot in the domain, no spaces. The server validates again.
const EMAIL = /^[^\s@]{1,64}@[^\s@]+\.[^\s@]{2,}$/;

export function isEmail(v: string): boolean {
  const t = v.trim();
  return t.length <= 254 && EMAIL.test(t);
}

/**
 * Sends a launch-notify signup to the Go API (POST /v1/public/launch-notify). Without
 * an API (the preview site) nothing is sent and the visitor is told so, never a fake
 * "thanks". Network and server errors come back as "failed" so the form can retry.
 */
export async function submitNotify(
  email: string,
  opts: { apiBase: string; locale: 'en' | 'vi'; source: NotifySource; fetchImpl?: typeof fetch },
): Promise<NotifyResult> {
  const address = email.trim();
  if (!isEmail(address)) return 'invalid';
  if (!opts.apiBase) return 'preview';
  try {
    const res = await (opts.fetchImpl ?? fetch)(`${opts.apiBase}/v1/public/launch-notify`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ email: address, locale: opts.locale, source: opts.source }),
    });
    if (res.ok) return 'done';
    return res.status === 400 || res.status === 422 ? 'invalid' : 'failed';
  } catch {
    return 'failed';
  }
}
