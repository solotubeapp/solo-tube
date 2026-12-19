import { Fragment, type ReactNode } from 'react';

/** `**bold**` and `*emphasis*`, the only marks the AI explanations use. Anything else stays plain text. */
const MARK = /\*\*([^*]+)\*\*|\*([^*\s][^*]*?)\*/g;

/** AI-written text with its light Markdown shown as bold and italics (never as raw asterisks, never as HTML). */
export function Rich({ text }: { text: string }) {
  const out: ReactNode[] = [];
  let last = 0;
  for (const m of text.matchAll(MARK)) {
    out.push(text.slice(last, m.index));
    out.push(m[1] !== undefined ? <b key={m.index}>{m[1]}</b> : <em key={m.index}>{m[2]}</em>);
    last = m.index + m[0].length;
  }
  out.push(text.slice(last));
  return <Fragment>{out}</Fragment>;
}
