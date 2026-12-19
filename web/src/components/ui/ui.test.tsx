import { act, fireEvent, render, screen } from '@testing-library/react';
import { useState } from 'react';
import { Dialog } from './Dialog';
import { Rich } from './Rich';
import { ToastProvider, useToast, type ToastMessage } from './Toast';

function Harness({ bare = false, sheet = false, empty = false }: { bare?: boolean; sheet?: boolean; empty?: boolean }) {
  const [open, setOpen] = useState(false);
  return (
    <>
      <button onClick={() => setOpen(true)}>open</button>
      {open && (
        <Dialog label="Test dialog" onClose={() => setOpen(false)} bare={bare} sheetOnPhone={sheet} className="extra">
          {empty ? (
            <p>Nothing to focus</p>
          ) : (
            <>
              <button>first</button>
              <input aria-label="field" data-autofocus />
              <button>last</button>
            </>
          )}
        </Dialog>
      )}
    </>
  );
}

describe('Dialog', () => {
  it('moves focus in, traps Tab, closes on Escape and returns focus', () => {
    render(<Harness sheet />);
    const opener = screen.getByText('open');
    opener.focus();
    fireEvent.click(opener);
    const dialog = screen.getByRole('dialog', { name: 'Test dialog' });
    expect(dialog).toHaveClass('modal', 'extra');
    expect(dialog.closest('.dialogWrap')).toHaveClass('asSheet');
    expect(document.querySelector('.grab')).toBeInTheDocument();
    expect(screen.getByLabelText('field')).toHaveFocus();
    expect(document.body.style.overflow).toBe('hidden');
    screen.getByText('last').focus();
    fireEvent.keyDown(document, { key: 'Tab' });
    expect(screen.getByText('first')).toHaveFocus();
    fireEvent.keyDown(document, { key: 'Tab', shiftKey: true });
    expect(screen.getByText('last')).toHaveFocus();
    fireEvent.keyDown(document, { key: 'Tab' });
    expect(screen.getByText('first')).toHaveFocus();
    // Tab from the middle is left to the browser.
    screen.getByLabelText('field').focus();
    fireEvent.keyDown(document, { key: 'Tab' });
    fireEvent.keyDown(document, { key: 'Tab', shiftKey: true });
    expect(screen.getByLabelText('field')).toHaveFocus();
    fireEvent.keyDown(document, { key: 'a' });
    fireEvent.keyDown(document, { key: 'Escape' });
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
    expect(opener).toHaveFocus();
    expect(document.body.style.overflow).toBe('');
  });

  it('closes from the scrim and the area around the card, not the card', () => {
    render(<Harness />);
    fireEvent.click(screen.getByText('open'));
    fireEvent.click(screen.getByText('first'));
    expect(screen.getByRole('dialog')).toBeInTheDocument();
    fireEvent.click(document.querySelector('.dialogWrap')!);
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
    fireEvent.click(screen.getByText('open'));
    fireEvent.click(screen.getByTestId('scrim'));
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument();
  });

  it('renders a bare frame, focusing itself when nothing inside can be focused', () => {
    render(<Harness bare empty />);
    fireEvent.click(screen.getByText('open'));
    const dialog = screen.getByRole('dialog');
    expect(dialog).toHaveClass('extra');
    expect(dialog).not.toHaveClass('modal');
    expect(dialog).toHaveFocus();
    const ev = new KeyboardEvent('keydown', { key: 'Tab', cancelable: true, bubbles: true });
    document.dispatchEvent(ev);
    expect(ev.defaultPrevented).toBe(true);
  });
});

function ToastButton({ msg }: { msg: ToastMessage }) {
  const toast = useToast();
  return <button onClick={() => toast(msg)}>show</button>;
}

describe('Toast', () => {
  afterEach(() => vi.useRealTimers());

  it('shows one toast for 4 s, with an optional icon and action', () => {
    vi.useFakeTimers();
    const run = vi.fn();
    render(
      <ToastProvider>
        <ToastButton msg={{ text: 'Saved', icon: 'bookmark', action: { label: 'Undo', run } }} />
      </ToastProvider>,
    );
    fireEvent.click(screen.getByText('show'));
    expect(screen.getByRole('status')).toHaveTextContent('Saved');
    expect(screen.getByRole('status').querySelector('svg')).toBeInTheDocument();
    fireEvent.click(screen.getByText('Undo'));
    expect(run).toHaveBeenCalled();
    expect(screen.queryByText('Saved')).not.toBeInTheDocument();
    fireEvent.click(screen.getByText('show'));
    act(() => vi.advanceTimersByTime(4000));
    expect(screen.queryByText('Saved')).not.toBeInTheDocument();
  });

  it('works without an icon or action, and is a no-op outside a provider', () => {
    render(
      <ToastProvider>
        <ToastButton msg={{ text: 'Plain' }} />
      </ToastProvider>,
    );
    fireEvent.click(screen.getByText('show'));
    expect(screen.getByText('Plain')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /undo/i })).not.toBeInTheDocument();
    render(<ToastButton msg={{ text: 'Lost' }} />);
    fireEvent.click(screen.getAllByText('show')[1]!);
    expect(screen.queryByText('Lost')).not.toBeInTheDocument();
  });
});

describe('Rich', () => {
  it('shows **bold** and *emphasis* without the asterisks, and leaves the rest as text', () => {
    const { container } = render(<Rich text="Nghĩa là **sự thật về** và *thực sự có* thứ khác, 2 * 3 <b>x</b>" />);
    expect(container.textContent).toBe('Nghĩa là sự thật về và thực sự có thứ khác, 2 * 3 <b>x</b>');
    expect(container.querySelector('b')).toHaveTextContent('sự thật về');
    expect(container.querySelector('em')).toHaveTextContent('thực sự có');
    expect(render(<Rich text="plain" />).container.innerHTML).toBe('plain');
  });
});
