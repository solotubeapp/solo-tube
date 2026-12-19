// @vitest-environment node
import { renderToString } from 'react-dom/server';
import { resetClockForTests, useClock } from './use-clock';
import { useMedia } from './use-media';

function Probe() {
  return (
    <span>
      {String(useMedia('(hover: none)'))} {useClock()}
    </span>
  );
}

it('renders server snapshots: no media match, clock 0', () => {
  expect(renderToString(<Probe />)).toBe('<span>false<!-- --> <!-- -->0</span>');
  resetClockForTests();
});
