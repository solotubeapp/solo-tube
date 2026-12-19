import { ChannelRoute, channelMetadata, channelParams } from '@/components/routes/ChannelRoute';

export const dynamicParams = false;
export const generateStaticParams = channelParams;

export async function generateMetadata({ params }: { params: Promise<{ id: string }> }) {
  return channelMetadata((await params).id, 'vi');
}

export default async function Page({ params }: { params: Promise<{ id: string }> }) {
  return <ChannelRoute id={(await params).id} />;
}
