/** One AI explanation of a sentence (deploy/web-preview/data/explain/<id>.vi.json). */
export interface Explain {
  meaning: string;
  points: {
    term: string;
    explain: string;
    example?: { en: string; tr: string };
  }[];
  tip: string;
}

export function toExplains(raw: unknown): Map<number, Explain> {
  const out = new Map<number, Explain>();
  const items = raw && typeof raw === 'object' && Array.isArray((raw as { items?: unknown }).items) ? (raw as { items: unknown[] }).items : [];
  for (const it of items) {
    const r = (it ?? {}) as {
      i?: unknown;
      answer?: { meaning?: unknown; points?: unknown; tip?: unknown };
    };
    const a = r.answer;
    if (typeof r.i !== 'number' || !a || typeof a.meaning !== 'string') continue;
    const points = (Array.isArray(a.points) ? a.points : [])
      .map((p: { term?: unknown; explain?: unknown; example?: { en?: unknown; tr?: unknown } }) => ({
        term: String(p?.term ?? ''),
        explain: String(p?.explain ?? ''),
        example: typeof p?.example?.en === 'string' ? { en: p.example.en, tr: String(p.example.tr ?? '') } : undefined,
      }))
      .filter((p) => p.term && p.explain);
    out.set(r.i, {
      meaning: a.meaning,
      points,
      tip: typeof a.tip === 'string' ? a.tip : '',
    });
  }
  return out;
}

/**
 * AI explain covers the whole line, not one word: the points about the word the learner
 * clicked come first and are marked, the rest keep their order.
 */
export function pointsFor(points: Explain['points'], word: string): (Explain['points'][number] & { hit: boolean })[] {
  const w = word.toLowerCase();
  const marked = points.map((p) => ({
    ...p,
    hit:
      !!w &&
      p.term
        .toLowerCase()
        .split(/[^a-z0-9'’-]+/)
        .includes(w),
  }));
  return [...marked.filter((p) => p.hit), ...marked.filter((p) => !p.hit)];
}
