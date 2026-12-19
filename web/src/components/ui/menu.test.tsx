import { fireEvent, render, screen } from '@testing-library/react';
import { useState } from 'react';
import { MenuChip } from './Menu';

function Probe() {
  const [v, setV] = useState<'a' | 'b' | 'c'>('a');
  return (
    <>
      <MenuChip
        label={`Pick ${v}`}
        value={v}
        onChange={setV}
        options={[
          { value: 'a', label: 'Alpha' },
          { value: 'b', label: 'Beta' },
          { value: 'c', label: 'Gamma' },
        ]}
      />
      <p>outside</p>
    </>
  );
}

describe('MenuChip', () => {
  it('opens a list, moves with the arrows, picks, and closes', () => {
    render(<Probe />);
    const chip = screen.getByRole('button', { name: 'Pick a' });
    expect(chip).toHaveAttribute('aria-pressed', 'false');
    fireEvent.click(chip);
    expect(chip).toHaveAttribute('aria-expanded', 'true');
    const menu = screen.getByRole('menu', { name: 'Pick a' });
    expect(chip).toHaveAttribute('aria-controls', menu.id);
    expect(screen.getByRole('menuitemradio', { name: 'Alpha' })).toHaveFocus();
    fireEvent.keyDown(menu, { key: 'ArrowUp' });
    expect(screen.getByRole('menuitemradio', { name: 'Gamma' })).toHaveFocus();
    fireEvent.keyDown(menu, { key: 'ArrowDown' });
    fireEvent.keyDown(menu, { key: 'ArrowDown' });
    expect(screen.getByRole('menuitemradio', { name: 'Beta' })).toHaveFocus();
    fireEvent.keyDown(menu, { key: 'x' });
    fireEvent.click(screen.getByRole('menuitemradio', { name: 'Beta' }));
    expect(screen.queryByRole('menu')).not.toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Pick b' })).toHaveFocus();
    expect(screen.getByRole('button', { name: 'Pick b' })).toHaveAttribute('aria-pressed', 'true');
    // Escape closes and returns focus; Tab and a click outside close.
    fireEvent.click(screen.getByRole('button', { name: 'Pick b' }));
    expect(screen.getByRole('menuitemradio', { name: 'Beta' })).toHaveAttribute('aria-checked', 'true');
    fireEvent.keyDown(screen.getByRole('menu'), { key: 'Escape' });
    expect(screen.queryByRole('menu')).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Pick b' }));
    fireEvent.keyDown(screen.getByRole('menu'), { key: 'Tab' });
    expect(screen.queryByRole('menu')).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Pick b' }));
    fireEvent.pointerDown(screen.getByRole('menuitemradio', { name: 'Gamma' }));
    expect(screen.getByRole('menu')).toBeInTheDocument();
    fireEvent.pointerDown(screen.getByText('outside'));
    expect(screen.queryByRole('menu')).not.toBeInTheDocument();
    // The chip toggles it too.
    fireEvent.click(screen.getByRole('button', { name: 'Pick b' }));
    fireEvent.click(screen.getByRole('button', { name: 'Pick b' }));
    expect(screen.queryByRole('menu')).not.toBeInTheDocument();
  });

  it('sits under the chip inside the screen, and closes on scroll or resize', () => {
    render(<Probe />);
    const chip = screen.getByRole('button', { name: 'Pick a' });
    vi.spyOn(chip, 'getBoundingClientRect').mockReturnValue({ left: 380, bottom: 100 } as DOMRect);
    const width = vi.spyOn(HTMLElement.prototype, 'offsetWidth', 'get').mockReturnValue(200);
    const vw = vi.spyOn(document.documentElement, 'clientWidth', 'get').mockReturnValue(412);
    fireEvent.click(chip);
    expect(screen.getByRole('menu')).toHaveStyle({ top: '106px', left: '204px' });
    // Scrolling inside the list keeps it; any other scroll closes it.
    fireEvent.scroll(screen.getByRole('menu'));
    expect(screen.getByRole('menu')).toBeInTheDocument();
    fireEvent.scroll(window);
    expect(screen.queryByRole('menu')).not.toBeInTheDocument();
    fireEvent.click(chip);
    fireEvent(window, new Event('resize'));
    expect(screen.queryByRole('menu')).not.toBeInTheDocument();
    width.mockReturnValue(500);
    fireEvent.click(chip);
    expect(screen.getByRole('menu')).toHaveStyle({ left: '8px' });
    width.mockRestore();
    vw.mockRestore();
  });
});
