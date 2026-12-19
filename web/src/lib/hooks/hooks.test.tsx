import { act, render, screen } from '@testing-library/react';
import { mockMedia } from '@/test/render';
import { resetClockForTests, useClock } from './use-clock';
import { useMedia } from './use-media';

function Media() {
  return <span>{String(useMedia('(max-width: 699px)'))}</span>;
}

function Clock({ id }: { id: string }) {
  return <span data-testid={id}>{useClock()}</span>;
}

describe('useMedia', () => {
  it('follows a media query', () => {
    const m = mockMedia(() => true);
    const { unmount } = render(<Media />);
    expect(screen.getByText('true')).toBeInTheDocument();
    act(() => m.change(() => false));
    expect(screen.getByText('false')).toBeInTheDocument();
    unmount();
    m.restore();
  });
});

describe('useClock', () => {
  afterEach(() => {
    vi.useRealTimers();
    resetClockForTests();
  });

  it('ticks every 30 s and stops when nobody listens', () => {
    vi.useFakeTimers({ now: new Date('2026-12-19T10:00:00Z') });
    const a = render(<Clock id="a" />);
    const b = render(<Clock id="b" />);
    expect(screen.getByTestId('a').textContent).toBe(String(Date.parse('2026-12-19T10:00:00Z')));
    act(() => vi.advanceTimersByTime(30_000));
    expect(screen.getByTestId('b').textContent).toBe(String(Date.parse('2026-12-19T10:00:30Z')));
    a.unmount();
    b.unmount();
    expect(vi.getTimerCount()).toBe(0);
    // A stale value refreshes on read.
    vi.setSystemTime(new Date('2026-12-19T11:00:00Z'));
    render(<Clock id="c" />);
    expect(screen.getByTestId('c').textContent).toBe(String(Date.parse('2026-12-19T11:00:00Z')));
    // Reset while a timer runs.
    resetClockForTests();
    expect(vi.getTimerCount()).toBe(0);
  });
});
