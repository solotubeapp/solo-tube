import { fireEvent, render, screen } from '@testing-library/react';
import { LIB, V1, V2, clip } from '@/test/fixtures';
import { renderPage } from '@/test/render';
import { Avatar, gradientFor, initials } from './Avatar';
import { ClipCard, CompactItem, Thumb, VideoCard } from './Cards';

describe('Avatar', () => {
  it('makes initials and a stable colour', () => {
    expect(initials('Marques Brownlee')).toBe('MB');
    expect(initials('veritasium')).toBe('V');
    expect(initials('Kurzgesagt – In a Nutshell')).toBe('KI');
    expect(initials('!!!')).toBe('?');
    expect(gradientFor('CNBC')).toEqual(gradientFor('CNBC'));
    expect(new Set(['a', 'b', 'c', 'd', 'e', 'f', 'g'].map((n) => gradientFor(n).join())).size).toBeGreaterThan(1);
  });

  it('shows the picture, or the initials when it fails', () => {
    const { container, rerender } = render(<Avatar name="Channel One" src="https://x/a.jpg" size={40} />);
    const img = container.querySelector('img')!;
    expect(img).toHaveAttribute('src', 'https://x/a.jpg');
    fireEvent.error(img);
    expect(container.querySelector('img')).toBeNull();
    expect(container.textContent).toBe('CO');
    rerender(<Avatar name="X" />);
    expect(container.textContent).toBe('X');
    render(<Avatar name="Solo" />);
    expect(screen.getByText('S')).toBeInTheDocument();
  });

  it('notices a picture that failed before hydration', () => {
    const complete = vi.spyOn(HTMLImageElement.prototype, 'complete', 'get').mockReturnValue(true);
    const width = vi.spyOn(HTMLImageElement.prototype, 'naturalWidth', 'get').mockReturnValue(0);
    const { container } = render(<Avatar name="Channel One" src="https://x/a.jpg" />);
    expect(container.querySelector('img')).toBeNull();
    complete.mockRestore();
    width.mockRestore();
  });
});

describe('cards', () => {
  it('drops a thumbnail that fails', () => {
    const { container } = render(<Thumb videoId={V1.id} className="big" />);
    expect(container.firstChild).toHaveClass('thumb', 'big');
    fireEvent.error(container.querySelector('img')!);
    expect(container.querySelector('img')).toBeNull();
  });

  it('renders video and clip cards', () => {
    renderPage(
      <>
        <VideoCard video={V1} progress={0.25} />
        <ClipCard clip={{ ...clip('k9', V2.id), cefr: '' }} video={V2} />
      </>,
    );
    expect(screen.getByText(/75% left/)).toBeInTheDocument();
    expect(screen.getAllByRole('link', { name: V1.title })[0]).toHaveAttribute('href', `/watch/${V1.id}`);
    expect(screen.getAllByRole('link', { name: 'Clip k9' })[0]).toHaveAttribute('href', '/clips/k9');
    expect(screen.getByText(/from “Video bbbbbbbbbbb”/)).toBeInTheDocument();
    expect(screen.getAllByText('B2').length).toBeGreaterThan(0);
  });

  it('renders compact rows for videos and clips', () => {
    renderPage(
      <>
        <CompactItem video={V1} />
        <CompactItem video={V1} clip={LIB.clips[0]} note="From this video" />
      </>,
      { locale: 'vi' },
    );
    const links = screen.getAllByRole('link');
    expect(links[0]).toHaveAttribute('href', `/vi/watch/${V1.id}`);
    expect(links[1]).toHaveAttribute('href', '/vi/clips/k1');
    expect(screen.getByText(/From this video/)).toBeInTheDocument();
  });
});
