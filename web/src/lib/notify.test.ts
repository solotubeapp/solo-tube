// @vitest-environment node
import { isEmail, submitNotify } from './notify';

describe('launch notify', () => {
  it('checks the address shape', () => {
    expect(isEmail(' a@b.co ')).toBe(true);
    expect(isEmail('a@b')).toBe(false);
    expect(isEmail('a b@c.de')).toBe(false);
    expect(isEmail(`${'a'.repeat(250)}@b.co`)).toBe(false);
  });
  it('sends to the API, or says it is a preview', async () => {
    const ok = vi.fn(async () => ({ ok: true, status: 204 }) as Response);
    expect(await submitNotify('x', { apiBase: 'https://api', locale: 'en', fetchImpl: ok })).toBe('invalid');
    expect(await submitNotify('a@b.co', { apiBase: '', locale: 'en', fetchImpl: ok })).toBe('preview');
    expect(ok).not.toHaveBeenCalled();
    expect(await submitNotify(' a@b.co', { apiBase: 'https://api', locale: 'vi', fetchImpl: ok })).toBe('done');
    expect(ok).toHaveBeenCalledWith(
      'https://api/v1/public/launch-notify',
      expect.objectContaining({ method: 'POST', body: '{"email":"a@b.co","locale":"vi","source":"premium"}' }),
    );
    const status = (s: number) => vi.fn(async () => ({ ok: false, status: s }) as Response);
    expect(await submitNotify('a@b.co', { apiBase: 'https://api', locale: 'en', fetchImpl: status(422) })).toBe('invalid');
    expect(await submitNotify('a@b.co', { apiBase: 'https://api', locale: 'en', fetchImpl: status(400) })).toBe('invalid');
    expect(await submitNotify('a@b.co', { apiBase: 'https://api', locale: 'en', fetchImpl: status(503) })).toBe('failed');
    const boom = vi.fn(async () => {
      throw new Error('offline');
    });
    expect(await submitNotify('a@b.co', { apiBase: 'https://api', locale: 'en', fetchImpl: boom })).toBe('failed');
    vi.stubGlobal('fetch', ok);
    expect(await submitNotify('a@b.co', { apiBase: 'https://api', locale: 'en' })).toBe('done');
    vi.unstubAllGlobals();
  });
});
