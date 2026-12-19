import { WatchRoute, watchMetadata, watchParams } from '@/components/routes/WatchRoute';

export const dynamicParams = false;
export const generateStaticParams = watchParams;

export async function generateMetadata({ params }: { params: Promise<{ id: string }> }) {
  return watchMetadata((await params).id, 'en');
}

export default async function Page({ params }: { params: Promise<{ id: string }> }) {
  return <WatchRoute id={(await params).id} locale="en" />;
}
