// JSON written and read by the store, and the checks of what it reads (AGENTS.md §8.2): a file
// from storage or from an import is untrusted, is parsed with JSON.parse only, and is checked
// field by field into a fresh object before use. A file that fails is refused whole.
import { LAST_WEEKDAY } from "./days.ts";
import { EFFECTS, FLAGS, GRANULARITIES, INPUT_FLAGS, LEVELS, NO_WEEKDAY, PRIOR_KEYS, VARIABLES } from "./names.ts";
import { LIMITS } from "./limits.ts";
import { samplerSettings, type SamplerSettings } from "./settings.ts";
import type {
  ChannelResults,
  Config,
  Flag,
  InputFlag,
  Model,
  ModelChannel,
  PreparedChannel,
  PreparedTable,
  Priors,
  Reliability,
  Results,
  RunLayers,
  Summary,
} from "./types.ts";

/** A stored or imported file that is not what it should be. */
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

const numbers = (v: unknown, where: string, length?: number, options: { nan?: boolean; integer?: boolean } = {}) =>
  array(v, where, length).map((x, i) => number(x, `${where}[${i}]`, options));

const strings = (v: unknown, where: string) => array(v, where).map((x, i) => string(x, `${where}[${i}]`));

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

function modelChannel(v: unknown, where: string, T: number): ModelChannel {
  const o = object(v, where);
  const channel: ModelChannel = {
    name: string(o.name, `${where}.name`),
    variable: oneOf(o.variable, VARIABLES, `${where}.variable`),
    effect: oneOf(o.effect, EFFECTS, `${where}.effect`),
    spend: numbers(o.spend, `${where}.spend`, T),
    media: numbers(o.media, `${where}.media`, T),
    frequency: o.frequency === null ? null : numbers(o.frequency, `${where}.frequency`, T),
  };
  const p = optional(o.priors, (x) => priors(x, `${where}.priors`));
  if (p !== undefined) channel.priors = p;
  const f = optional(o.flags, (x) => inputFlags(x, `${where}.flags`));
  if (f !== undefined) channel.flags = f;
  const g = optional(o.group, (x) => number(x, `${where}.group`, { integer: true, min: 0 }));
  if (g !== undefined) channel.group = g;
  return channel;
}

/** A model as `toJson` wrote it. */
export function model(v: unknown, where = "model"): Model {
  const o = object(v, where);
  const kpi = numbers(o.kpi, `${where}.kpi`);
  const T = kpi.length;
  if (T < 1) fail(`${where}.kpi`, "empty");
  const m: Model = {
    kpi,
    controls: array(o.controls, `${where}.controls`).map((c, j) => numbers(c, `${where}.controls[${j}]`, T)),
    channels: array(o.channels, `${where}.channels`).map((c, i) => modelChannel(c, `${where}.channels[${i}]`, T)),
    periodsPerYear: number(o.periodsPerYear, `${where}.periodsPerYear`),
  };
  m.channels.forEach((c, i) => {
    if (c.group !== undefined && c.group >= m.channels.length) fail(`${where}.channels[${i}].group`, `not below ${m.channels.length}`);
  });
  const c = optional(o.config, (x) => config(x, `${where}.config`, T));
  if (c !== undefined) m.config = c;
  const firstWeekday = optional(o.firstWeekday, (x) => number(x, `${where}.firstWeekday`, { integer: true, min: 0 }));
  if (firstWeekday !== undefined) {
    if (firstWeekday > LAST_WEEKDAY) fail(`${where}.firstWeekday`, `above ${LAST_WEEKDAY}`);
    m.firstWeekday = firstWeekday;
  }
  const kpiValue = optional(o.kpiValue, (x) => number(x, `${where}.kpiValue`));
  if (kpiValue !== undefined) m.kpiValue = kpiValue;
  return m;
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

function preparedChannel(v: unknown, where: string, T: number): PreparedChannel {
  const o = object(v, where);
  return {
    name: string(o.name, `${where}.name`),
    variable: oneOf(o.variable, VARIABLES, `${where}.variable`),
    effect: oneOf(o.effect, EFFECTS, `${where}.effect`),
    spend: numbers(o.spend, `${where}.spend`, T),
    media: numbers(o.media, `${where}.media`, T),
    frequency: o.frequency === null ? null : numbers(o.frequency, `${where}.frequency`, T),
    flags: inputFlags(o.flags, `${where}.flags`),
    delivery_without_spend: numbers(o.delivery_without_spend, `${where}.delivery_without_spend`, undefined, { integer: true }),
    spend_without_delivery: numbers(o.spend_without_delivery, `${where}.spend_without_delivery`, undefined, { integer: true }),
  };
}

/** A prepared table as `toJson` wrote it. */
export function preparedTable(v: unknown, where = "prepared"): PreparedTable {
  const o = object(v, where);
  const kpi = numbers(o.kpi, `${where}.kpi`);
  const T = kpi.length;
  return {
    period: oneOf(o.period, GRANULARITIES, `${where}.period`),
    periods_per_year: number(o.periods_per_year, `${where}.periods_per_year`),
    starts: numbers(o.starts, `${where}.starts`, T, { integer: true }),
    kpi,
    channels: array(o.channels, `${where}.channels`).map((c, i) => preparedChannel(c, `${where}.channels[${i}]`, T)),
    controls: array(o.controls, `${where}.controls`).map((c, j) => {
      const at = `${where}.controls[${j}]`;
      const control = object(c, at);
      return { name: string(control.name, `${at}.name`), values: numbers(control.values, `${at}.values`, T) };
    }),
    left_out: strings(o.left_out, `${where}.left_out`),
    dropped_days: array(o.dropped_days, `${where}.dropped_days`).map((d, k) => {
      const at = `${where}.dropped_days[${k}]`;
      const dropped = object(d, at);
      return { source: string(dropped.source, `${at}.source`), days: number(dropped.days, `${at}.days`, { integer: true }) };
    }),
    spread: strings(o.spread, `${where}.spread`),
    // A table stored before several sources could be summed has none.
    overlap_days: (o.overlap_days === undefined ? [] : array(o.overlap_days, `${where}.overlap_days`)).map((d, k) => {
      const at = `${where}.overlap_days[${k}]`;
      const overlap = object(d, at);
      return {
        channel: string(overlap.channel, `${at}.channel`),
        role: oneOf(overlap.role, ["spend", "media"] as const, `${at}.role`),
        days: number(overlap.days, `${at}.days`, { integer: true }),
      };
    }),
  };
}

export function summary(v: unknown, where: string): Summary {
  const o = object(v, where);
  const q = (key: string) => number(o[key], `${where}.${key}`, { nan: true });
  return { mean: q("mean"), q05: q("q05"), q50: q("q50"), q95: q("q95") };
}

export const summaries = (v: unknown, where: string, length: number) => array(v, where, length).map((s, k) => summary(s, `${where}[${k}]`));

export const flags = (v: unknown, where: string): Flag[] => array(v, where).map((f, k) => oneOf(f, FLAGS, `${where}[${k}]`));

const inputFlags = (v: unknown, where: string): InputFlag[] => array(v, where).map((f, k) => oneOf(f, INPUT_FLAGS, `${where}[${k}]`));

const NO_SUMMARY: Summary = { mean: NaN, q05: NaN, q50: NaN, q95: NaN };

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

function channelResults(v: unknown, where: string, M: number): ChannelResults {
  const o = object(v, where);
  return {
    name: string(o.name, `${where}.name`),
    contribution: summary(o.contribution, `${where}.contribution`),
    roi: summary(o.roi, `${where}.roi`),
    share: summary(o.share, `${where}.share`),
    marginal_roi: summary(o.marginal_roi, `${where}.marginal_roi`),
    response_curve: summaries(o.response_curve, `${where}.response_curve`, M),
    reliability: reliability(o.reliability, `${where}.reliability`),
  };
}

// Indices of controls: each once, and no more of them than a table may have columns.
function distinct(ks: number[], where: string): number[] {
  if (ks.length > LIMITS.columns || new Set(ks).size !== ks.length || ks.some((k) => k >= LIMITS.columns)) fail(where, "not distinct indices of controls");
  return ks;
}

/** The results of a run of a model of `T` periods and `C` channels, as `toJson` wrote them. */
export function results(v: unknown, T: number, C: number, where = "results"): Results {
  const o = object(v, where);
  const multipliers = numbers(o.multipliers, `${where}.multipliers`);
  const M = multipliers.length;
  const run = object(o.run, `${where}.run`);
  return {
    multipliers,
    baseline: summaries(o.baseline, `${where}.baseline`, T),
    contributions: array(o.contributions, `${where}.contributions`, C).map((c, i) => summaries(c, `${where}.contributions[${i}]`, T)),
    baseline_share: o.baseline_share === undefined ? { ...NO_SUMMARY } : summary(o.baseline_share, `${where}.baseline_share`),
    channels: array(o.channels, `${where}.channels`, C).map((c, i) => channelResults(c, `${where}.channels[${i}]`, M)),
    run: {
      data_level: oneOf(run.data_level, LEVELS, `${where}.run.data_level`),
      points_per_effect: number(run.points_per_effect, `${where}.run.points_per_effect`, { nan: true }),
      divergent: number(run.divergent, `${where}.run.divergent`, { integer: true, min: 0 }),
      draws: number(run.draws, `${where}.run.draws`, { integer: true, min: 0 }),
      flags: flags(run.flags, `${where}.run.flags`),
      kpi_like_controls:
        run.kpi_like_controls === undefined
          ? []
          : distinct(
              array(run.kpi_like_controls, `${where}.run.kpi_like_controls`).map((k, i) => number(k, `${where}.run.kpi_like_controls[${i}]`, { integer: true, min: 0 })),
              `${where}.run.kpi_like_controls`,
            ),
    },
    ...(o.layers === undefined ? {} : { layers: runLayers(o.layers, `${where}.layers`, C) }),
  };
}

// At most one group per channel.
function groupSummaries(v: unknown, where: string, C: number): Summary[] {
  const list = array(v, where);
  if (list.length > C) fail(where, `longer than ${C}`);
  return list.map((s, k) => summary(s, `${where}[${k}]`));
}

function partnerOf(v: unknown, where: string, C: number): number {
  const n = number(v, where, { integer: true, min: -1 });
  if (n >= C) fail(where, `not below ${C}`);
  return n;
}

function runLayers(v: unknown, where: string, C: number): RunLayers {
  const o = object(v, where);
  const all = object(o.all, `${where}.all`);
  return {
    groups: groupSummaries(o.groups, `${where}.groups`, C),
    all: { roi: summary(all.roi, `${where}.all.roi`), label: oneOf(all.label, LEVELS, `${where}.all.label`) },
    channels: array(o.channels, `${where}.channels`, C).map((c, i) => {
      const t = object(c, `${where}.channels[${i}]`);
      return {
        correlation: number(t.correlation, `${where}.channels[${i}].correlation`, { nan: true }),
        partner: partnerOf(t.partner, `${where}.channels[${i}].partner`, C),
        trades_off: t.trades_off === true ? true : t.trades_off === false ? false : fail(`${where}.channels[${i}].trades_off`, "not true or false"),
      };
    }),
  };
}
