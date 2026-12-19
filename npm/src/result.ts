// The result file a client sends to its agency (FORMATS.md "Result file"), and its reading back.
// At the `index` level every number is a ratio of the run's own summaries: multiplying every
// amount of KPI in the results by any k leaves the file unchanged, so the recipient, who knows the
// spend, cannot work back to the KPI. Each summary is divided by one positive constant, which
// keeps its quantiles quantiles.
import type { SamplerSettings } from "./settings.ts";
import type { Effect, Flag, Granularity, Level, Model, PreparedTable, Priors, Config, Reliability, Results, Summary, Variable } from "./types.ts";
import { EFFECTS, GRANULARITIES, LEVELS, VARIABLES } from "./names.ts";
import { ENGINE_VERSION } from "./version.ts";
import { FormatError, array, config, flags, number, object, oneOf, parseJson, priors, reliability, sampler as readSampler, string, summaries, summary, toJson } from "./validate.ts";

export const RESULT_FORMAT = "mbt-mmm-result";
export const RESULT_VERSION = 1;
/** The largest result file read back. */
export const MAX_RESULT_BYTES = 16 * 1024 * 1024;

export type ResultLevel = "index" | "amounts";
export const RESULT_LEVELS: readonly ResultLevel[] = ["index", "amounts"];

export interface ResultChannel {
  name: string;
  variable: Variable;
  effect: Effect;
  /** ROI / the spend-weighted mean of the channels' mean ROI x 100; NaN for a channel without spend. */
  roi_index: Summary;
  /** Contribution / the sum of the channels' mean contributions. */
  media_share: Summary;
  /** The response curve at each multiplier of the spend, / the channel's mean contribution. */
  response_curve: Summary[];
  reliability: Reliability;
}

/** What only the `amounts` level carries, per channel: amounts in currency. */
export interface ChannelAmounts {
  name: string;
  spend: number;
  contribution: Summary;
  roi: Summary;
  marginal_roi: Summary;
  /** The priors the client set; null for the defaults. ROI priors are in currency, so they stay out of `index`. */
  priors: Priors | null;
}

export interface ResultFile {
  format: typeof RESULT_FORMAT;
  version: typeof RESULT_VERSION;
  level: ResultLevel;
  engine: string;
  periods: { granularity: Granularity | null; first: string | null; last: string | null; count: number };
  settings: { sampler: SamplerSettings; config: Config | null };
  run: { data_level: Level; points_per_effect: number; divergent: number; draws: number; flags: Flag[] };
  multipliers: number[];
  channels: ResultChannel[];
  /** Null at the `index` level. */
  amounts: { kpi_value: number; baseline_share: number; channels: ChannelAmounts[] } | null;
}

/** What a result file is made from: a run of `model` and, for its dates, the prepared table. */
export interface ResultSource {
  model: Model;
  results: Results;
  sampler: SamplerSettings;
  /** The engine version of the run; this package's by default. */
  engine?: string;
  table?: PreparedTable | null;
}

const sum = (values: ArrayLike<number>) => Array.from(values).reduce((a, b) => a + b, 0);
const scaled = (s: Summary, by: number): Summary => ({ mean: s.mean * by, q05: s.q05 * by, q50: s.q50 * by, q95: s.q95 * by });
const day = (days: number) => new Date(days * 86_400_000).toISOString().slice(0, 10);

/** The result file of a run at `level`. */
export function resultFile(source: ResultSource, level: ResultLevel): ResultFile {
  const { model, results, table } = source;
  if (!RESULT_LEVELS.includes(level)) throw new RangeError("mbt-mmm: a result file is at the index or the amounts level");
  const C = model.channels.length;
  if (results.channels.length !== C) throw new RangeError("mbt-mmm: the results are not of this model");
  const spend = model.channels.map((c) => sum(c.spend));
  // The spend-weighted mean of the mean ROI, over the channels with spend.
  const withSpend = spend.map((s, i) => [s, i] as const).filter(([s]) => s > 0);
  const meanRoi = sum(withSpend.map(([s, i]) => s * results.channels[i].roi.mean)) / sum(withSpend.map(([s]) => s));
  const mediaTotal = sum(results.channels.map((c) => c.contribution.mean));
  const starts = table?.starts ?? [];
  const file: ResultFile = {
    format: RESULT_FORMAT,
    version: RESULT_VERSION,
    level,
    engine: source.engine ?? ENGINE_VERSION,
    periods: {
      granularity: table?.period ?? null,
      first: starts.length > 0 ? day(starts[0]) : null,
      last: starts.length > 0 ? day(starts[starts.length - 1]) : null,
      count: model.kpi.length,
    },
    settings: { sampler: { ...source.sampler, multipliers: [...source.sampler.multipliers] }, config: model.config ?? null },
    run: { data_level: results.run.data_level, points_per_effect: results.run.points_per_effect, divergent: results.run.divergent, draws: results.run.draws, flags: [...results.run.flags] },
    multipliers: [...results.multipliers],
    channels: results.channels.map((c, i) => ({
      name: c.name,
      variable: model.channels[i].variable,
      effect: model.channels[i].effect,
      roi_index: spend[i] > 0 ? scaled(c.roi, 100 / meanRoi) : scaled(c.roi, NaN),
      media_share: scaled(c.contribution, 1 / mediaTotal),
      response_curve: c.response_curve.map((s) => scaled(s, 1 / c.contribution.mean)),
      reliability: { ...c.reliability, flags: [...c.reliability.flags] },
    })),
    amounts: null,
  };
  if (level === "amounts") {
    const value = model.kpiValue ?? 1;
    const baseline = sum(results.baseline.map((s) => s.mean));
    file.amounts = {
      kpi_value: value,
      baseline_share: baseline / (baseline + mediaTotal),
      channels: results.channels.map((c, i) => ({
        name: c.name,
        spend: spend[i],
        contribution: scaled(c.contribution, value),
        roi: c.roi,
        marginal_roi: c.marginal_roi,
        priors: model.channels[i].priors ?? null,
      })),
    };
  }
  return file;
}

/** The text of a result file: what the page shows before saving it, and what is saved. */
export function resultFileText(file: ResultFile): string {
  return toJson(file, 2) + "\n";
}

// Reading back: every field checked into a fresh object, the file refused whole on any failure.

const finite = (v: unknown, where: string) => number(v, where);
const increasing = (values: number[]) => values.every((v, i) => i === 0 || v > values[i - 1]);
const maybe = (v: unknown, where: string) => number(v, where, { nan: true });

const date = (v: unknown, where: string) => {
  if (v === null) return null;
  const s = string(v, where, 10);
  if (!/^\d{4}-\d{2}-\d{2}$/.test(s)) throw new FormatError(`${where}: not a date`);
  return s;
};

/** Reads a result file, from another organisation: refused whole unless every field checks. */
export function readResultFile(bytes: Uint8Array): ResultFile {
  if (bytes.length > MAX_RESULT_BYTES) throw new FormatError("a result file over 16 MiB");
  let text: string;
  try {
    text = new TextDecoder("utf-8", { fatal: true }).decode(bytes);
  } catch {
    throw new FormatError("a result file that is not UTF-8");
  }
  const o = object(parseJson(text, "result"), "result");
  if (o.format !== RESULT_FORMAT) throw new FormatError("not a result file");
  if (o.version !== RESULT_VERSION) throw new FormatError(`a result file of version ${String(o.version)}`);
  const level = oneOf(o.level, RESULT_LEVELS, "result.level");
  const periods = object(o.periods, "result.periods");
  const settings = object(o.settings, "result.settings");
  const whole = (v: unknown, where: string, min = 0) => number(v, where, { integer: true, min });
  const run = object(o.run, "result.run");
  const multipliers = array(o.multipliers, "result.multipliers").map((m, i) => finite(m, `result.multipliers[${i}]`));
  if (!increasing(multipliers)) throw new FormatError("result.multipliers: not increasing");
  const M = multipliers.length;
  const channels = array(o.channels, "result.channels").map((v, i): ResultChannel => {
    const at = `result.channels[${i}]`;
    const c = object(v, at);
    return {
      name: string(c.name, `${at}.name`),
      variable: oneOf(c.variable, VARIABLES, `${at}.variable`),
      effect: oneOf(c.effect, EFFECTS, `${at}.effect`),
      roi_index: summary(c.roi_index, `${at}.roi_index`),
      media_share: summary(c.media_share, `${at}.media_share`),
      response_curve: summaries(c.response_curve, `${at}.response_curve`, M),
      reliability: reliability(c.reliability, `${at}.reliability`),
    };
  });
  // A channel is known by its name: each once, and the amounts in the same order.
  if (new Set(channels.map((c) => c.name)).size !== channels.length) throw new FormatError("result.channels: a name twice");
  let amounts: ResultFile["amounts"] = null;
  if (level === "amounts") {
    const a = object(o.amounts, "result.amounts");
    amounts = {
      kpi_value: finite(a.kpi_value, "result.amounts.kpi_value"),
      baseline_share: maybe(a.baseline_share, "result.amounts.baseline_share"),
      channels: array(a.channels, "result.amounts.channels", channels.length).map((v, i) => {
        const at = `result.amounts.channels[${i}]`;
        const c = object(v, at);
        const name = string(c.name, `${at}.name`);
        if (name !== channels[i].name) throw new FormatError(`${at}.name: not the name of result.channels[${i}]`);
        return {
          name,
          spend: finite(c.spend, `${at}.spend`),
          contribution: summary(c.contribution, `${at}.contribution`),
          roi: summary(c.roi, `${at}.roi`),
          marginal_roi: summary(c.marginal_roi, `${at}.marginal_roi`),
          priors: c.priors === null ? null : priors(c.priors, `${at}.priors`),
        };
      }),
    };
  } else if (o.amounts !== null) {
    throw new FormatError("result.amounts: an index file carries no amounts");
  }
  return {
    format: RESULT_FORMAT,
    version: RESULT_VERSION,
    level,
    engine: string(o.engine, "result.engine", 64),
    periods: {
      granularity: periods.granularity === null ? null : oneOf(periods.granularity, GRANULARITIES, "result.periods.granularity"),
      first: date(periods.first, "result.periods.first"),
      last: date(periods.last, "result.periods.last"),
      count: whole(periods.count, "result.periods.count", 1),
    },
    settings: {
      sampler: readSampler(settings.sampler, "result.settings.sampler"),
      config: settings.config === null ? null : config(settings.config, "result.settings.config", whole(periods.count, "result.periods.count", 1)),
    },
    run: {
      data_level: oneOf(run.data_level, LEVELS, "result.run.data_level"),
      points_per_effect: maybe(run.points_per_effect, "result.run.points_per_effect"),
      divergent: whole(run.divergent, "result.run.divergent"),
      draws: whole(run.draws, "result.run.draws"),
      flags: flags(run.flags, "result.run.flags"),
    },
    multipliers,
    channels,
    amounts,
  };
}

// Tables for a spreadsheet.

/** A cell that a spreadsheet would read as a formula starts with one of these (AGENTS.md §8.2). */
const FORMULA_START = /^[=+\-@\t\r]/;

function cell(v: string | number | null): string {
  if (v === null || (typeof v === "number" && !Number.isFinite(v))) return "";
  if (typeof v === "number") return String(v);
  const safe = FORMULA_START.test(v) ? `'${v}` : v;
  return /[",\r\n]/.test(safe) || safe !== safe.trim() ? `"${safe.replaceAll('"', '""')}"` : safe;
}

/**
 * CSV of `rows` for a spreadsheet: comma-separated, CRLF line ends, a byte-order mark so that
 * spreadsheets read it as UTF-8. Text that starts like a formula is prefixed with `'`; a number
 * that is not finite is an empty cell.
 */
export function toCsv(rows: (string | number | null)[][]): string {
  return "﻿" + rows.map((row) => row.map(cell).join(",")).join("\r\n") + "\r\n";
}

/** One row per channel of a result file: what it holds about each, its label first after the name. */
export function channelTable(file: ResultFile): (string | number | null)[][] {
  const q = (name: string) => [`${name}_mean`, `${name}_q05`, `${name}_q50`, `${name}_q95`];
  const v = (s: Summary) => [s.mean, s.q05, s.q50, s.q95];
  const header = ["channel", "label", "flags", ...q("roi_index"), ...q("media_share")];
  if (file.amounts !== null) header.push("spend", ...q("contribution"), ...q("roi"), ...q("marginal_roi"));
  const rows = file.channels.map((c, i) => {
    const row: (string | number | null)[] = [c.name, c.reliability.label, c.reliability.flags.join(" "), ...v(c.roi_index), ...v(c.media_share)];
    const a = file.amounts?.channels[i];
    if (a) row.push(a.spend, ...v(a.contribution), ...v(a.roi), ...v(a.marginal_roi));
    return row;
  });
  return [header, ...rows];
}
