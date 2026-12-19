import { copy, en, fill, homePath, vi as viCopy } from './landing';

describe('landing copy', () => {
  it('has the same shape in both languages', () => {
    const keys = (o: object): string[] =>
      Object.entries(o).flatMap(([k, v]) => (v && typeof v === 'object' && !Array.isArray(v) ? keys(v).map((x) => `${k}.${x}`) : [k]));
    expect(keys(viCopy).sort()).toEqual(keys(en).sort());
    expect(viCopy.faq.items).toHaveLength(en.faq.items.length);
    expect(copy.en).toBe(en);
    expect(copy.vi).toBe(viCopy);
  });

  it('never claims "no ads" (YouTube may show its own)', () => {
    const text = JSON.stringify(copy);
    expect(text).not.toMatch(/(?<!adds )\bno ads\b(?! of its own)/i);
    expect(text).toContain('Solo Tube adds no ads');
    expect(text).not.toMatch(/không có quảng cáo/i);
  });

  it('fills placeholders', () => {
    expect(fill(en.shot.sentence, { n: 11, total: 171 })).toBe('Sentence 11 / 171');
    expect(fill('{a} {b}', { a: 1 })).toBe('1 {b}');
  });

  it('knows each home path', () => {
    expect(homePath('en')).toBe('/');
    expect(homePath('vi')).toBe('/vi');
  });
});
