import { createApiSource } from './api-source';
import { config } from './config';
import { createStaticSource } from './static-source';
import type { CatalogSource } from './types';

let source: CatalogSource | null = null;

/** The catalog: the Go API when API_BASE is set, else the static preview export. */
export function catalog(): CatalogSource {
  return (source ??= config.apiBase ? createApiSource(config.apiBase) : createStaticSource(config.staticDataDir));
}
