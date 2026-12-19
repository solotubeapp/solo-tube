import { formKind, headword, lemmaOf, lookup, toDict, toEntry } from './dict';
import { curly, normalizeWord, tokenize } from './tokenize';
import { pointsFor } from './explain';

describe('tokenize', () => {
  it('splits on spaces and keeps offsets', () => {
    expect(tokenize('Singapore doesn’t have resources, — ok')).toEqual([
      { text: 'Singapore', word: 'Singapore', start: 0 },
      { text: 'doesn’t', word: 'doesn’t', start: 10 },
      { text: 'have', word: 'have', start: 18 },
      { text: 'resources,', word: 'resources', start: 23 },
      { text: '—', word: '', start: 34 },
      { text: 'ok', word: 'ok', start: 36 },
    ]);
  });
  it('normalizes dictionary keys', () => {
    expect(normalizeWord(' “Singapore’s” ')).toBe('singapore');
    expect(normalizeWord('Don’t')).toBe("don't");
    expect(normalizeWord('...')).toBe('');
    expect(curly("it's")).toBe('it’s');
  });
});

describe('dictionary', () => {
  const raw = {
    entries: {
      resource: {
        lemma: 'resource',
        pos: 'noun',
        ipa_us: '/ˈrisɔrs/',
        ipa_uk: '/rɪˈzɔːs/',
        meaning: 'tài nguyên',
        definition: 'd',
        tip: 't',
        audio_us: 'data/audio/v1/r/us.mp3',
        audio_uk: 'https://cdn/x.mp3',
      },
      skip: 'not an object',
    },
    forms: { resources: 'resource', bad: 3 },
    vocab: [{ lemma: 'resource', tier: 2, n: 4 }, { lemma: 'resource' }, { lemma: 'gone', tier: 3, n: 1 }, null, { lemma: 7 }],
  };
  const dict = toDict(raw, '/x');

  it('normalizes entries and audio paths', () => {
    expect(dict.entries.resource).toMatchObject({ ipaUs: '/ˈrisɔrs/', audio: { us: '/x/data/audio/v1/r/us.mp3', uk: 'https://cdn/x.mp3', usSlow: '' } });
    expect(Object.keys(dict.entries)).toEqual(['resource']);
    expect(dict.forms).toEqual({ resources: 'resource' });
    expect(dict.vocab).toEqual([
      { lemma: 'resource', tier: 2, n: 4 },
      { lemma: 'resource', tier: 3, n: 1 },
    ]);
    expect(toDict(null)).toEqual({ entries: {}, forms: {}, vocab: [] });
    expect(toDict({})).toEqual({ entries: {}, forms: {}, vocab: [] });
    expect(toEntry({ lemma: 3 }).lemma).toBe('');
  });

  it('finds the lemma of a form', () => {
    expect(lemmaOf(dict, 'Resources,')).toBe('resource');
    expect(lemmaOf(dict, 'resource')).toBe('resource');
    expect(lemmaOf(dict, '—')).toBeNull();
    expect(lemmaOf(dict, 'unknown')).toBeNull();
    expect(lookup(dict, 'resources')?.meaning).toBe('tài nguyên');
    expect(lookup(dict, 'nope')).toBeNull();
    // A form that points at a missing lemma falls back to the word itself.
    expect(lemmaOf({ entries: { lives: dict.entries.resource! }, forms: { lives: 'life' }, vocab: [] }, 'lives')).toBe('lives');
  });

  it('describes the form', () => {
    const e = (lemma: string, pos: string) => ({ lemma, pos });
    expect(formKind('resource', e('resource', 'noun'))).toBe('same');
    expect(formKind('resources', e('resource', 'noun'))).toBe('plural');
    expect(formKind('running', e('run', 'verb'))).toBe('ing');
    expect(formKind('walked', e('walk', 'verb'))).toBe('past');
    expect(formKind('taken', e('take', 'verb'))).toBe('past');
    expect(formKind('walks', e('walk', 'verb'))).toBe('third');
    expect(formKind('ran', e('run', 'verb'))).toBe('form');
    expect(formKind('bigger', e('big', 'adjective'))).toBe('comparative');
    expect(formKind('biggest', e('big', 'adjective'))).toBe('superlative');
    expect(formKind('better', e('good', 'adverb'))).toBe('form');
    expect(formKind('worse', e('bad', 'adjective'))).toBe('form');
  });
});

describe('pointsFor', () => {
  const pts = [
    { term: 'conference', explain: 'a' },
    { term: 'in Singapore', explain: 'b' },
    { term: 'meeting', explain: 'c' },
  ];
  it('puts the clicked word first and marks it', () => {
    expect(pointsFor(pts, 'Singapore').map((p) => [p.term, p.hit])).toEqual([
      ['in Singapore', true],
      ['conference', false],
      ['meeting', false],
    ]);
  });
  it('keeps the order when no point is about the word, or there is no word', () => {
    expect(pointsFor(pts, 'sing').map((p) => p.term)).toEqual(['conference', 'in Singapore', 'meeting']);
    expect(pointsFor(pts, '').every((p) => !p.hit)).toBe(true);
  });
});

describe('headword', () => {
  it('writes initialisms the tip spells out in capitals', () => {
    expect(headword('gdp', { tip: 'Đọc 3 chữ G-D-P, nhấn P.' })).toBe('GDP');
    expect(headword('gdp', { tip: 'no spelling' })).toBe('gdp');
    expect(headword('tiny', null)).toBe('tiny');
    expect(headword('a', { tip: 'A' })).toBe('a');
    expect(headword('AI', { tip: 'A-I' })).toBe('AI');
  });
});
