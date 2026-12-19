import { getLibrary } from '@/lib/data/library';
import { Home } from '@/components/home/Home';

/** Home for both locales (the locale comes from the root layout's provider). */
export async function HomeRoute() {
  return <Home library={await getLibrary()} />;
}
