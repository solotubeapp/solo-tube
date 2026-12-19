import { defineConfig, globalIgnores } from 'eslint/config';
import nextVitals from 'eslint-config-next/core-web-vitals';
import nextTs from 'eslint-config-next/typescript';

export default defineConfig([
  ...nextVitals,
  ...nextTs,
  {
    rules: {
      // YouTube thumbnails must be loaded straight from i.ytimg.com (never proxied or
      // re-hosted), so the next/image optimizer is deliberately not used for them.
      '@next/next/no-img-element': 'off',
    },
  },
  globalIgnores([
    'coverage/**',
    '.next/**',
    'out/**',
    'build/**',
    'next-env.d.ts',
    'test-results/**',
    'playwright-report/**',
    'screenshots/**',
    'e2e/fake-youtube.js',
  ]),
]);
