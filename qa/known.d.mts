// Types for known.mjs.
export interface KnownEntry { app: string; device: string; step: string; problem: string; why: string }
export declare function loadKnown(file?: URL | string): KnownEntry[];
export declare function knownEntry(known: KnownEntry[], q: { app: string; device: string; step: string; problem: string }): KnownEntry | null;
