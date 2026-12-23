// The types of what npm/ uses of codes.mjs.

export const LEVELS: readonly string[];
export const NATIONAL_ONLY: string;
export const GRANULARITIES: readonly string[];

export class EngineError extends Error {
  constructor(code: string, detail?: unknown);
  readonly code: string;
  readonly detail: unknown;
}
