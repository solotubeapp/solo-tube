import { isEmail, submitNotify } from './notify';

const ok = (status = 204) => vi.fn().mockResolvedValue({ ok: status < 300, status });

describe('isEmail', () => {
  it('accepts normal addresses', () => {
    expect(isEmail('a@b.co')).toBe(true);
    expect(isEmail('  quoc.le+st@gmail.com ')).toBe(true);
  });
  it('rejects the rest', () => {
    for (const v of ['', 'a', 'a@b', 'a b@c.com', '@b.com', 'a@b.c', `${'x'.repeat(250)}@b.com`]) expect(isEmail(v)).toBe(false);
  });
});

describe('submitNotify', () => {
  const base = { apiBase: 'https://api.test', locale: 'vi' as const, source: 'hero' as const };

  it('posts the email to the API', async () => {
    const f = ok();
    expect(await submitNotify(' a@b.co ', { ...base, fetchImpl: f })).toBe('done');
    expect(f).toHaveBeenCalledWith('https://api.test/v1/public/launch-notify', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ email: 'a@b.co', locale: 'vi', source: 'hero' }),
    });
  });

  it('never sends an invalid email', async () => {
    const f = ok();
    expect(await submitNotify('nope', { ...base, fetchImpl: f })).toBe('invalid');
    expect(f).not.toHaveBeenCalled();
  });

  it('says so on the preview site instead of pretending', async () => {
    const f = ok();
    expect(await submitNotify('a@b.co', { ...base, apiBase: '', fetchImpl: f })).toBe('preview');
    expect(f).not.toHaveBeenCalled();
  });

  it('maps server answers', async () => {
    expect(await submitNotify('a@b.co', { ...base, fetchImpl: ok(400) })).toBe('invalid');
    expect(await submitNotify('a@b.co', { ...base, fetchImpl: ok(422) })).toBe('invalid');
    expect(await submitNotify('a@b.co', { ...base, fetchImpl: ok(429) })).toBe('failed');
    expect(await submitNotify('a@b.co', { ...base, fetchImpl: ok(500) })).toBe('failed');
    expect(await submitNotify('a@b.co', { ...base, fetchImpl: vi.fn().mockRejectedValue(new Error('offline')) })).toBe('failed');
  });

  it('uses the global fetch by default', async () => {
    const f = ok();
    vi.stubGlobal('fetch', f);
    expect(await submitNotify('a@b.co', base)).toBe('done');
    vi.unstubAllGlobals();
  });
});
