// Types for known.mjs.
export interface KnownEntry { app: string; device: string; step: string; problem: string | string[]; oneOf?: string[]; why: string; sides?: string[]; maxPx?: number }
export declare function loadKnown(file?: URL | string): KnownEntry[];
export declare function knownEntry(known: KnownEntry[], q: { app: string; device: string; step: string; problem: string }): KnownEntry | null;
