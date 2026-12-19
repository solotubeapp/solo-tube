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
