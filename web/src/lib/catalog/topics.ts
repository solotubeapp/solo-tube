import type { Topic } from './types';

/** The 10 topics (backend/migrations/00001_init.sql). Used by the static fallback. */
export const TOPICS: readonly Topic[] = [
  { id: 1, slug: 'business', name: 'Business & Startup' },
  { id: 2, slug: 'tech', name: 'Tech & AI' },
  { id: 3, slug: 'science', name: 'Science & Explained' },
  { id: 4, slug: 'daily', name: 'Daily Life & Vlog' },
  { id: 5, slug: 'travel', name: 'Travel' },
  { id: 6, slug: 'food', name: 'Food & Cooking' },
  { id: 7, slug: 'tv', name: 'TV Shows' },
  { id: 8, slug: 'movies', name: 'Movie Reviews' },
  { id: 9, slug: 'history', name: 'History' },
  { id: 10, slug: 'fun', name: 'Entertainment' },
];

export function topicById(id: number, topics: readonly Topic[] = TOPICS): Topic | undefined {
  return topics.find((t) => t.id === id);
}

export function topicBySlug(slug: string, topics: readonly Topic[] = TOPICS): Topic | undefined {
  return topics.find((t) => t.slug === slug);
}
