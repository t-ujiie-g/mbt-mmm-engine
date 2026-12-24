// The types of what npm/ and its tests use of codes.mjs.

type Names = readonly string[];

export const ERRORS: Record<string, number>;
export const PRIOR_KEYS: Names;
export const LEVELS: Names;
export const FLAGS: Names;
export const INPUT_FLAGS: Names;
export const NATIONAL_ONLY: string;
export const NEXT_MOVE_FLAGS: Names;
export const EVENT_FLAGS: Names;
export const VARIABLES: Names;
export const EFFECTS: Names;
export const ROLES: Names;
export const GRANULARITIES: Names;

export class EngineError extends Error {
  constructor(code: string, detail?: unknown);
  readonly code: string;
  readonly detail: unknown;
}
