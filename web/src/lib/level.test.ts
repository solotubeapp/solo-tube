import { DEFAULT_LEVEL, fitOf, parseLevel } from './level';

describe('level', () => {
  it('parses CEFR codes', () => {
    expect(parseLevel('b2+')).toBe('B2+');
    expect(parseLevel('Z9')).toBeNull();
    expect(parseLevel(3)).toBeNull();
    expect(DEFAULT_LEVEL).toBe('B2');
  });
  it('compares a video with the learner', () => {
    expect(fitOf('B1+', 'B2')).toBe('easy');
    expect(fitOf('B2', 'B2')).toBe('fit');
    expect(fitOf('B2+', 'B2')).toBe('stretch');
    expect(fitOf('C1', 'B2')).toBe('hard');
    expect(fitOf('??', 'B2')).toBe('fit');
  });
});
