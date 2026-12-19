import { ClipsRoute, clipParams, clipsMetadata } from '@/components/routes/ClipsRoute';

export const dynamicParams = false;
export const generateStaticParams = clipParams;

export async function generateMetadata({ params }: { params: Promise<{ id: string }> }) {
  return clipsMetadata((await params).id, 'en');
}

export default async function Page({ params }: { params: Promise<{ id: string }> }) {
  return <ClipsRoute id={(await params).id} />;
}
