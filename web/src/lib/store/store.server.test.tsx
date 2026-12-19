// @vitest-environment node
import { renderToString } from 'react-dom/server';
import { useLearner } from './store';

function Level() {
  return <p>{useLearner((s) => s.settings.level)}</p>;
}

it('renders the empty state on the server (no window, no storage)', () => {
  expect(renderToString(<Level />)).toBe('<p>B2</p>');
});

it('has a no-op subscription on the server', async () => {
  const { noSubscribe } = await import('./store');
  expect(noSubscribe()()).toBeUndefined();
});
