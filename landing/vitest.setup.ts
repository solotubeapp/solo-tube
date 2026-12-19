import '@testing-library/jest-dom/vitest';
import { cleanup } from '@testing-library/react';
import { afterEach, vi } from 'vitest';

afterEach(() => cleanup());

// next/font is a build-time transform; in tests it is a plain class name.
vi.mock('next/font/google', () => ({ Inter: () => ({ variable: 'font-inter', className: 'font-inter' }) }));
