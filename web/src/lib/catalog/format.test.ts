import { describe, expect, it } from 'vitest';
import { cefrBand, cefrName, cefrRange, formatDate, formatDuration, formatLevel, formatMinutes, isoDuration, truncate } from './format';

describe('format', () => {
  it('formats durations', () => {
    expect(formatDuration(838)).toBe('13:58');
    expect(formatDuration(5)).toBe('0:05');
    expect(formatDuration(3723)).toBe('1:02:03');
    expect(formatDuration(-4)).toBe('0:00');
    expect(formatMinutes(838)).toBe('14 min');
    expect(formatMinutes(10)).toBe('1 min');
  });

  it('builds ISO 8601 durations', () => {
    expect(isoDuration(838)).toBe('PT13M58S');
    expect(isoDuration(3600)).toBe('PT1H');
    expect(isoDuration(3661)).toBe('PT1H1M1S');
    expect(isoDuration(0)).toBe('PT0S');
    expect(isoDuration(120)).toBe('PT2M');
  });

  it('reads CEFR bands', () => {
    expect(cefrBand('B2+')).toBe('B2');
    expect(cefrBand(' c1 ')).toBe('C1');
    expect(cefrBand('')).toBe('');
    expect(cefrBand('D9')).toBe('');
    expect(cefrName('B1+')).toBe('Intermediate');
    expect(cefrRange(['B2+', 'B1', 'B2', ''])).toBe('B1–B2');
    expect(cefrRange(['B2+'])).toBe('B2');
    expect(cefrRange([])).toBe('');
    expect(formatLevel(7.25)).toBe('7.3');
  });

  it('truncates at a word boundary', () => {
    expect(truncate('short text', 50)).toBe('short text');
    expect(truncate('one two three four five six', 15)).toBe('one two three…');
    expect(truncate('  many   spaces\nhere ', 50)).toBe('many spaces here');
    expect(truncate('a'.repeat(30), 10)).toHaveLength(10);
  });

  it('formats dates in UTC', () => {
    expect(formatDate('2021-05-21T23:59:00Z')).toBe('May 21, 2021');
    expect(formatDate('nope')).toBe('');
  });
});
