/** "13:58", or "1:02:03" past an hour. */
export function formatDuration(totalSec: number): string {
  const s = Math.max(0, Math.round(totalSec));
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  const sec = String(s % 60).padStart(2, '0');
  return h > 0 ? `${h}:${String(m).padStart(2, '0')}:${sec}` : `${m}:${sec}`;
}

/** "14 min" (rounded, at least 1). */
export function formatMinutes(totalSec: number): string {
  return `${Math.max(1, Math.round(totalSec / 60))} min`;
}

/** ISO 8601 duration for schema.org, e.g. "PT13M58S". */
export function isoDuration(totalSec: number): string {
  const s = Math.max(0, Math.round(totalSec));
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  const sec = s % 60;
  return `PT${h ? `${h}H` : ''}${m ? `${m}M` : ''}${sec || (!h && !m) ? `${sec}S` : ''}`;
}

/** "B2+" -> "B2"; unknown -> "". */
export function cefrBand(cefr: string): string {
  const m = /^([ABC][12])/.exec(cefr.trim().toUpperCase());
  return m?.[1] ?? '';
}

/** 1-10 difficulty with one decimal: 7.2 -> "7.2". */
export function formatLevel(level: number): string {
  return (Math.round(level * 10) / 10).toFixed(1);
}

/** Collapses whitespace and cuts at a word boundary, adding "…" when shortened. */
export function truncate(text: string, max: number): string {
  const t = text.replace(/\s+/g, ' ').trim();
  if (t.length <= max) return t;
  const cut = t.slice(0, max - 1);
  const space = cut.lastIndexOf(' ');
  return `${(space > max * 0.6 ? cut.slice(0, space) : cut).replace(/[\s,.;:–-]+$/, '')}…`;
}

/** "Dec 18, 2026" in a fixed locale and time zone so server output is stable. */
export function formatDate(iso: string, locale = 'en-US'): string {
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return '';
  return d.toLocaleDateString(locale, { year: 'numeric', month: 'short', day: 'numeric', timeZone: 'UTC' });
}

const CEFR_NAMES: Record<string, string> = {
  A1: 'Beginner',
  A2: 'Elementary',
  B1: 'Intermediate',
  B2: 'Upper intermediate',
  C1: 'Advanced',
  C2: 'Proficient',
};

/** "B2+" -> "Upper intermediate"; unknown -> "". */
export function cefrName(cefr: string): string {
  return CEFR_NAMES[cefrBand(cefr)] ?? '';
}

/** Easiest and hardest CEFR band in a list, e.g. "B1–B2" or "B2". */
export function cefrRange(cefrs: readonly string[]): string {
  const bands = [...new Set(cefrs.map(cefrBand).filter(Boolean))].sort();
  if (bands.length === 0) return '';
  return bands.length === 1 ? bands[0]! : `${bands[0]}–${bands[bands.length - 1]}`;
}
