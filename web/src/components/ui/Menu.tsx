'use client';

import { Icon } from '@solotube/ui';
import { useEffect, useId, useRef, useState } from 'react';

/**
 * A chip that opens a short list of choices (Search's Level and Length filters).
 * Arrow keys move through the list, Enter or a click picks, Escape and a click outside
 * close it, and focus goes back to the chip.
 */
export function MenuChip<T extends string>({
  label,
  value,
  options,
  onChange,
}: {
  /** The chip's text for the current value ("Level: any"). */
  label: string;
  value: T;
  options: readonly { value: T; label: string }[];
  onChange: (v: T) => void;
}) {
  const [open, setOpen] = useState(false);
  const box = useRef<HTMLDivElement>(null);
  const button = useRef<HTMLButtonElement>(null);
  const id = useId();

  useEffect(() => {
    if (!open) return;
    const list = box.current!.querySelector<HTMLElement>('[role="menu"]')!;
    const items = () => [...list.querySelectorAll<HTMLElement>('[role="menuitemradio"]')];
    // The current value is always one of the options.
    items()
      .find((el) => el.getAttribute('aria-checked') === 'true')!
      .focus();
    const onDown = (e: PointerEvent) => {
      if (!box.current!.contains(e.target as Node)) setOpen(false);
    };
    const onKey = (e: KeyboardEvent) => {
      const all = items();
      const i = all.indexOf(document.activeElement as HTMLElement);
      if (e.key === 'Escape') {
        e.stopPropagation();
        setOpen(false);
        button.current!.focus();
      } else if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
        e.preventDefault();
        all[(i + (e.key === 'ArrowDown' ? 1 : all.length - 1)) % all.length]!.focus();
      } else if (e.key === 'Tab') setOpen(false);
    };
    document.addEventListener('pointerdown', onDown);
    list.addEventListener('keydown', onKey);
    return () => {
      document.removeEventListener('pointerdown', onDown);
      list.removeEventListener('keydown', onKey);
    };
  }, [open]);

  const pick = (v: T) => {
    onChange(v);
    setOpen(false);
    button.current!.focus();
  };

  return (
    <div ref={box} className="menuWrap">
      <button
        ref={button}
        type="button"
        className="chip"
        aria-haspopup="menu"
        aria-expanded={open}
        aria-controls={open ? id : undefined}
        aria-pressed={value !== options[0]!.value}
        onClick={() => setOpen((o) => !o)}
      >
        {label}
        <Icon name="chevDown" size={16} />
      </button>
      {open && (
        <div role="menu" id={id} className="menuList" aria-label={label}>
          {options.map((o) => (
            <button key={o.value} type="button" role="menuitemradio" aria-checked={o.value === value} tabIndex={-1} onClick={() => pick(o.value)}>
              <span className="grow">{o.label}</span>
              {o.value === value && <Icon name="check" size={18} />}
            </button>
          ))}
        </div>
      )}
    </div>
  );
}
