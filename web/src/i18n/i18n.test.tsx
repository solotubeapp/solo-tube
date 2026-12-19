import { render, screen } from '@testing-library/react';
import { TOPICS } from '@/lib/catalog/topics';
import { en } from './en';
import { I18nProvider, LANG_KEY, langRedirectScript, localePath, posLabel, messages, switchLocalePath, useHref, useLocale, useT } from './index';
import { vi as viMessages } from './vi';

/** Every leaf of a message tree: strings as-is, functions called with sample arguments. */
function leaves(o: unknown, prefix = ''): Record<string, string> {
  const out: Record<string, string> = {};
  for (const [k, v] of Object.entries(o as Record<string, unknown>)) {
    const key = prefix ? `${prefix}.${k}` : k;
    if (typeof v === 'string') out[key] = v;
    else if (typeof v === 'function') {
      out[key] = String((v as (...a: unknown[]) => unknown)(...Array.from({ length: v.length }, (_, i) => (i === 0 ? 1 : 2))));
      if (v.length >= 1) out[`${key}#2`] = String((v as (...a: unknown[]) => unknown)(...Array.from({ length: v.length }, () => 5)));
      if (v.length >= 1) out[`${key}#0`] = String((v as (...a: unknown[]) => unknown)(...Array.from({ length: v.length }, () => 0)));
      if (v.length >= 1) out[`${key}#1`] = String((v as (...a: unknown[]) => unknown)(...Array.from({ length: v.length }, () => 1)));
      if (v.length >= 1) out[`${key}#s`] = String((v as (...a: unknown[]) => unknown)(...Array.from({ length: v.length }, () => 'x')));
    } else Object.assign(out, leaves(v, key));
  }
  return out;
}

describe('messages', () => {
  it('has the same keys in English and Vietnamese, none empty', () => {
    const e = leaves(en);
    const v = leaves(viMessages);
    expect(Object.keys(v).sort()).toEqual(Object.keys(e).sort());
    for (const [k, s] of Object.entries({ ...e, ...v })) expect(s.trim(), k).not.toBe('');
  });

  it('names every topic in both languages', () => {
    for (const t of TOPICS) {
      expect(en.home.topicNames[t.slug], t.slug).toBeTruthy();
      expect(viMessages.home.topicNames[t.slug], t.slug).toBeTruthy();
    }
  });

  it('never claims "no ads"', () => {
    const all = JSON.stringify([leaves(en), leaves(viMessages)]).toLowerCase();
    expect(all).not.toMatch(/\bno ads\b|không quảng cáo/);
  });

  it('builds locale paths', () => {
    expect(messages('vi')).toBe(viMessages);
    expect(messages('en')).toBe(en);
    expect(localePath('en', 'watch/x')).toBe('/watch/x');
    expect(localePath('vi', '/')).toBe('/vi');
    expect(localePath('vi', '/watch/x')).toBe('/vi/watch/x');
    expect(switchLocalePath('/vi/watch/x', 'en')).toBe('/watch/x');
    expect(switchLocalePath('/vi', 'en')).toBe('/');
    expect(switchLocalePath('/watch/x', 'vi')).toBe('/vi/watch/x');
  });

  it('provides the locale to components', () => {
    function Probe() {
      const t = useT();
      const href = useHref();
      return (
        <span>
          {useLocale()} {t.common.close} {href('/words')}
        </span>
      );
    }
    render(
      <I18nProvider locale="vi">
        <Probe />
      </I18nProvider>,
    );
    expect(screen.getByText('vi Đóng /vi/words')).toBeInTheDocument();
    render(<Probe />);
    expect(screen.getByText('en Close /words')).toBeInTheDocument();
  });
});

describe('language memory', () => {
  const run = (stored: string | null, getItem?: () => string | null) => {
    const replace = vi.fn();
    const storage = { getItem: getItem ?? (() => stored) };
    new Function('localStorage', 'location', langRedirectScript)(storage, { replace, search: '?a=1', hash: '#x' });
    return replace;
  };
  it('sends someone who picked Vietnamese back to /vi, keeping the query', () => {
    expect(LANG_KEY).toBe('st.lang');
    expect(run('vi')).toHaveBeenCalledWith('/vi?a=1#x');
  });
  it('stays on English otherwise, and when storage is off', () => {
    expect(run('en')).not.toHaveBeenCalled();
    expect(run(null)).not.toHaveBeenCalled();
    expect(
      run(null, () => {
        throw new Error('off');
      }),
    ).not.toHaveBeenCalled();
  });
});

describe('search counts', () => {
  it('leaves out clips when there are none', () => {
    expect(en.search.heard(2, 0)).toBe('Heard in 2 videos on Solo Tube');
    expect(en.search.heard(1, 1)).toBe('Heard in 1 video and 1 clip on Solo Tube');
    expect(viMessages.search.heard(2, 0)).toBe('Xuất hiện trong 2 video trên Solo Tube');
    expect(viMessages.search.heard(2, 3)).toBe('Xuất hiện trong 2 video và 3 clip trên Solo Tube');
  });
});

describe('parts of speech', () => {
  it('reads each part in the site language, keeping unknown ones', () => {
    expect(posLabel(viMessages.words.pos, 'determiner, pronoun,conjunction')).toBe('từ hạn định, đại từ, liên từ');
    expect(posLabel(viMessages.words.pos, 'pronoun + verb')).toBe('pronoun + verb');
    expect(posLabel(en.words.pos, 'preposition')).toBe('preposition');
  });
});
