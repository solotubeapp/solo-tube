// @vitest-environment node
import { renderToString } from 'react-dom/server';
import { I18nProvider } from '@/i18n';
import { ToastProvider } from '@/components/ui/Toast';
import { CUES, LIB, V1 } from '@/test/fixtures';
import { WatchView } from './WatchView';

it('renders the watch page on the server: title, thumbnail cover, no player yet', () => {
  const html = renderToString(
    <I18nProvider locale="en">
      <ToastProvider>
        <WatchView video={V1} cues={CUES} library={LIB} />
      </ToastProvider>
    </I18nProvider>,
  );
  expect(html).toContain(V1.title);
  expect(html).toContain('data-state="unstarted"');
  expect(html).not.toContain('<iframe');
});
