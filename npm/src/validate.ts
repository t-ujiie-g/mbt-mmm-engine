// The checks of a result file read back (AGENTS.md §8.2): it comes from another organisation, is
// parsed with JSON.parse only, and is checked field by field into a fresh object before use. A
// file that fails is refused whole.
import { LAST_WEEKDAY } from "./days.ts";
import { FLAGS, LEVELS, NO_WEEKDAY, PRIOR_KEYS } from "./names.ts";
import { samplerSettings, type SamplerSettings } from "./settings.ts";
import type { Config, Flag, Priors, Reliability, Summary } from "./types.ts";

/** A result file read back that is not what it should be. */
export class FormatError extends Error {
  constructor(message: string) {
    super(`mbt-mmm: ${message}`);
    this.name = "FormatError";
  }
}

/** JSON of `value`, with every number that is not finite written as null (JSON has no NaN), indented by `space` if given. */
export function toJson(value: unknown, space?: number): string {
  return JSON.stringify(value, (_, v) => (typeof v === "number" && !Number.isFinite(v) ? null : v), space);
}

/** Parses `text` as JSON; refuses a `__proto__` key anywhere. */
export function parseJson(text: string, where: string): unknown {
  try {
    return JSON.parse(text, (key, v) => {
      if (key === "__proto__") throw new FormatError(`${where}: a key __proto__`);
      return v;
    });
  } catch (error) {
    if (error instanceof FormatError) throw error;
    throw new FormatError(`${where}: not JSON`);
  }
}

const fail = (where: string, what: string): never => {
  throw new FormatError(`${where}: ${what}`);
};

export function object(v: unknown, where: string): Record<string, unknown> {
  if (typeof v !== "object" || v === null || Array.isArray(v)) fail(where, "not an object");
  return v as Record<string, unknown>;
}

/** The longest string read where no other limit is given, in UTF-16 code units. */
const MAX_STRING = 4096;

export function string(v: unknown, where: string, max = MAX_STRING): string {
  if (typeof v !== "string" || v.length > max) fail(where, "not a string");
  return v as string;
}

/** A number; with `nan`, null stands for NaN (how `toJson` writes it). */
export function number(v: unknown, where: string, options: { nan?: boolean; integer?: boolean; min?: number } = {}): number {
  if (v === null && options.nan) return NaN;
  if (typeof v !== "number" || !Number.isFinite(v)) return fail(where, "not a finite number");
  if (options.integer && !Number.isSafeInteger(v)) fail(where, "not a whole number");
  if (options.min !== undefined && v < options.min) fail(where, `below ${options.min}`);
  return v;
}

/** A whole number from `min`. */
export const wholeNumber = (v: unknown, where: string, min = 0): number => number(v, where, { integer: true, min });

export function array(v: unknown, where: string, length?: number): unknown[] {
  if (!Array.isArray(v)) return fail(where, "not a list");
  if (length !== undefined && v.length !== length) fail(where, `not ${length} long`);
  return v;
}

export function oneOf<T extends string>(v: unknown, values: readonly T[], where: string): T {
  if (typeof v !== "string" || !(values as readonly string[]).includes(v)) fail(where, "not a known value");
  return v as T;
}

const optional = <T>(v: unknown, read: (v: unknown) => T): T | undefined => (v === undefined ? undefined : read(v));

export function priors(v: unknown, where: string): Priors {
  const o = object(v, where);
  return Object.fromEntries(PRIOR_KEYS.map((key) => [key, number(o[key], `${where}.${key}`)])) as unknown as Priors;
}

/** A model's baseline for `T` periods, refused when the engine could not build it (MODEL.md "Input errors"). */
export function config(v: unknown, where: string, T: number): Config {
  const o = object(v, where);
  const atMost = (x: number, most: number, key: string): number => (x > most ? fail(`${where}.${key}`, `above ${most}`) : x);
  const out: Config = {
    n_knots: atMost(number(o.n_knots, `${where}.n_knots`, { integer: true, min: 1 }), T, "n_knots"),
    fourier_order: atMost(number(o.fourier_order, `${where}.fourier_order`, { integer: true, min: 0 }), Math.floor(T / 2), "fourier_order"),
    period: number(o.period, `${where}.period`),
    max_lag: atMost(number(o.max_lag, `${where}.max_lag`, { integer: true, min: 0 }), T, "max_lag"),
  };
  if (out.period <= 0) fail(`${where}.period`, "not above 0");
  const seasonSd = optional(o.season_sd, (x) => number(x, `${where}.season_sd`));
  if (seasonSd !== undefined) {
    if (seasonSd <= 0) fail(`${where}.season_sd`, "not above 0");
    out.season_sd = seasonSd;
  }
  const seasonPower = optional(o.season_power, (x) => number(x, `${where}.season_power`, { min: 0 }));
  if (seasonPower !== undefined) out.season_power = seasonPower;
  const groupRho = optional(o.group_rho, (x) => number(x, `${where}.group_rho`, { min: 0 }));
  if (groupRho !== undefined) {
    if (groupRho >= 1) fail(`${where}.group_rho`, "not below 1");
    out.group_rho = groupRho;
  }
  const firstWeekday = optional(o.first_weekday, (x) => number(x, `${where}.first_weekday`, { integer: true, min: NO_WEEKDAY }));
  if (firstWeekday !== undefined) out.first_weekday = atMost(firstWeekday, LAST_WEEKDAY, "first_weekday");
  return out;
}

/** A run's sampler settings as `toJson` wrote them, held to what a run may be made with (`samplerSettings`). */
export function sampler(v: unknown, where: string): SamplerSettings {
  const s = object(v, where);
  const read = {
    seed: wholeNumber(s.seed, `${where}.seed`),
    chains: wholeNumber(s.chains, `${where}.chains`, 1),
    warmup: wholeNumber(s.warmup, `${where}.warmup`),
    draws: wholeNumber(s.draws, `${where}.draws`, 1),
    targetAccept: number(s.targetAccept, `${where}.targetAccept`),
    multipliers: array(s.multipliers, `${where}.multipliers`).map((m, i) => number(m, `${where}.multipliers[${i}]`)),
  };
  try {
    return samplerSettings(read);
  } catch (error) {
    return fail(where, (error as Error).message);
  }
}

export function summary(v: unknown, where: string): Summary {
  const o = object(v, where);
  const q = (key: string) => number(o[key], `${where}.${key}`, { nan: true });
  return { mean: q("mean"), q05: q("q05"), q50: q("q50"), q95: q("q95") };
}

export const summaries = (v: unknown, where: string, length: number) => array(v, where, length).map((s, k) => summary(s, `${where}[${k}]`));

export const flags = (v: unknown, where: string): Flag[] => array(v, where).map((f, k) => oneOf(f, FLAGS, `${where}[${k}]`));

export function reliability(v: unknown, where: string): Reliability {
  const o = object(v, where);
  const n = (key: string) => number(o[key], `${where}.${key}`, { nan: true });
  return {
    label: oneOf(o.label, LEVELS, `${where}.label`),
    flags: flags(o.flags, `${where}.flags`),
    contraction: n("contraction"),
    interval_ratio: n("interval_ratio"),
    rhat: n("rhat"),
    ess_bulk: n("ess_bulk"),
    active_periods: n("active_periods"),
    variation: n("variation"),
    max_correlation: n("max_correlation"),
    max_correlation_with: n("max_correlation_with"),
  };
}
