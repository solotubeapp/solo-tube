import type { Pointer as PointerText } from '@/content/landing';

/**
 * Copy that says "Click" with a mouse and "Tap" on a touch screen. Both are rendered
 * and CSS shows one (globals.css: .pt-mouse / .pt-touch by pointer media query), so
 * the static page is right on every device without a flash; the hidden one is
 * display:none and never read by screen readers.
 */
export function Pointer({ text }: { text: PointerText }) {
  return (
    <>
      <span className="pt-mouse">{text.mouse}</span>
      <span className="pt-touch">{text.touch}</span>
    </>
  );
}
