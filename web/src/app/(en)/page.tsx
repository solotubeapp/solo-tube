import { HomeRoute } from '@/components/routes/HomeRoute';
import { langRedirectScript } from '@/i18n/messages';

export default async function Page() {
  return (
    <>
      {/* Before anything paints: back to /vi for someone who picked Tiếng Việt in Settings. */}
      <script dangerouslySetInnerHTML={{ __html: langRedirectScript }} />
      {await HomeRoute()}
    </>
  );
}
