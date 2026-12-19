import path from 'node:path';
import react from '@vitejs/plugin-react';
import { defineConfig } from 'vitest/config';

export default defineConfig({
  plugins: [react()],
  resolve: { alias: { '@': path.resolve(import.meta.dirname, 'src') } },
  test: {
    environment: 'jsdom',
    css: { include: [/.+/], modules: { classNameStrategy: 'non-scoped' } },
    globals: true,
    setupFiles: ['./vitest.setup.ts'],
    // Whole-screen tests (a clip played, looped, saved and shared) take 2-3 s here and
    // over 5 s on a busy 2-core CI runner with coverage on.
    testTimeout: 20_000,
    include: ['src/**/*.test.{ts,tsx}', 'scripts/**/*.test.{ts,mjs}'],
    coverage: {
      provider: 'v8',
      include: ['src/**/*.{ts,tsx}', 'scripts/**/*.mjs'],
      exclude: ['src/**/*.test.{ts,tsx}', 'src/test/**', 'scripts/**/*.test.*'],
      thresholds: { lines: 100, functions: 100, branches: 100, statements: 100 },
    },
  },
});
