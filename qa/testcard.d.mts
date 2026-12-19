// Types for testcard.mjs (imported by the web app's TypeScript e2e tests).
export declare const STRIPE: number;
export declare const COLORS: Record<'top' | 'right' | 'bottom' | 'left' | 'fill', [number, number, number]>;
export declare const CARD_HTML: string;
export type Side = 'top' | 'right' | 'bottom' | 'left';
export interface FrameReport {
  found: boolean;
  rect?: { x: number; y: number; w: number; h: number };
  aspect?: number;
  thickness?: Record<Side, number>;
  coverage?: Record<Side, number>;
  bands?: Record<Side, number>;
  problems: string[];
}
export declare function analyzeFrame(
  img: { width: number; height: number; data: Uint8Array | Buffer },
  opts?: { dpr?: number; maxBand?: number; minCoverage?: number; ignoreBands?: Side[] },
): FrameReport;
