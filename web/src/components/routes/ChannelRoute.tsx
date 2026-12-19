import type { Metadata } from 'next';
import { notFound } from 'next/navigation';
import { messages, type Locale } from '@/i18n/messages';
import { getLibrary } from '@/lib/data/library';
import { ChannelView } from '@/components/channel/ChannelView';

export async function channelParams(): Promise<{ id: string }[]> {
  return (await getLibrary()).channels.map((c) => ({ id: c.id }));
}

export async function channelMetadata(id: string, locale: Locale): Promise<Metadata> {
  const ch = (await getLibrary()).channels.find((c) => c.id === id);
  const t = messages(locale);
  if (!ch) return { title: t.channel.notFound, robots: { index: false } };
  const path = `/channel/${ch.id}`;
  return {
    title: ch.title,
    description: t.channel.aboutBody(ch.title),
    alternates: { canonical: locale === 'vi' ? `/vi${path}` : path, languages: { en: path, vi: `/vi${path}` } },
  };
}

export async function ChannelRoute({ id }: { id: string }) {
  const library = await getLibrary();
  const channel = library.channels.find((c) => c.id === id);
  if (!channel) notFound();
  return <ChannelView key={id} channel={channel} library={library} />;
}
