// @vitest-environment node
import { renderToString } from 'react-dom/server';
import { I18nProvider } from '@/i18n';
import { ToastProvider } from '@/components/ui/Toast';
import { CUES, LIB } from '@/test/fixtures';
import { ClipsView } from './ClipsView';

it('renders a clip page on the server: its title and lines, before any player', () => {
  const clip = { ...LIB.clips[0]!, start: 2, end: 9, firstCue: 2, lastCue: 3 };
  const html = renderToString(
    <I18nProvider locale="en">
      <ToastProvider>
        <ClipsView library={LIB} initial={{ clip, cues: CUES }} />
      </ToastProvider>
    </I18nProvider>,
  );
  expect(html).toContain(clip.title);
  expect(html).toContain('In this clip');
  expect(html).not.toContain('<iframe');
});
