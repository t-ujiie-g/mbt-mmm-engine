// The engine's exports as functions of plain values (docs/dev/FORMATS.md "Engine exports"): the
// layouts each export reads and writes, written and read in one place for the worker and the
// tests. Uses nothing but the web platform.
import { Packer, Unpacker, readBytes, readOutput, writeBytes, writeInput } from "./host.mjs";

export const ERRORS = {
  [-1]: "input",
  [-2]: "data",
  [-3]: "channel",
  [-4]: "scale",
  [-5]: "knots",
  [-6]: "output",
  [-7]: "plan",
  [-8]: "csv",
  [-9]: "prepare",
};

// What the engine refused: `code` the name of its error code, `detail` what ERROR_CSV and
// ERROR_PREPARE carry.
export class EngineError extends Error {
  constructor(code, detail = null) {
    super(`engine: ${code}${detail?.kind ? ` (${detail.kind})` : ""}`);
    this.name = "EngineError";
    this.code = code;
    this.detail = detail;
  }
}

function check(e, code) {
  if (code >= 0) return code;
  const name = ERRORS[code] ?? `error ${code}`;
  let detail = null;
  if (name === "csv" || name === "prepare") {
    const u = new Unpacker(readBytes(e, e.mmm_error_detail()));
    detail =
      name === "csv"
        ? { kind: u.string(), line: u.i32() }
        : { kind: u.string(), source: u.string(), count: u.i32(), days: u.i32s() };
  }
  throw new EngineError(name, detail);
}

const f64s = (e, code) => readOutput(e, check(e, code));
const bytes = (e, code) => readBytes(e, check(e, code));

// The order of the fields of a channel's priors (MODEL.md "Priors").
export const PRIOR_KEYS = ["roi_mu", "roi_sd", "share_a", "share_b", "alpha_a", "alpha_b", "ec_mu", "ec_sd", "slope_mu", "slope_sd"];

export function defaultPriors(e, variable) {
  const values = f64s(e, e.mmm_default_priors(variable === "reach_frequency" ? 1 : 0));
  return Object.fromEntries(PRIOR_KEYS.map((key, i) => [key, values[i]]));
}

// The steps a screen offers for the carryover and the saturation of a media channel (MODEL.md
// "Priors as they are asked"), the first of each being the default.
export function priorSteps(e) {
  const d = defaultPriors(e, "media");
  const [qa, qb, la, lb, emu, esd, lmu, lsd] = f64s(e, e.mmm_prior_steps());
  return {
    carryover: {
      unknown: { alpha_a: d.alpha_a, alpha_b: d.alpha_b },
      quick: { alpha_a: qa, alpha_b: qb },
      lasting: { alpha_a: la, alpha_b: lb },
    },
    saturation: {
      default: { ec_mu: d.ec_mu, ec_sd: d.ec_sd },
      early: { ec_mu: emu, ec_sd: esd },
      late: { ec_mu: lmu, ec_sd: lsd },
    },
  };
}

// An ROI prior { roi_mu, roi_sd }, or null for what cannot make one: from the range that holds its
// middle 90%, from an experiment's estimate and standard error, and for the channels with spend of
// a count KPI without a value per unit, from the KPI total and their spend totals.
const roiPrior = (e, code) => {
  if (code === -1) return null;
  const [roi_mu, roi_sd] = f64s(e, code);
  return { roi_mu, roi_sd };
};
export const roiPriorFromRange = (e, low, high) => roiPrior(e, e.mmm_roi_prior_from_range(low, high));
export const roiPriorFromEstimate = (e, estimate, standardError) =>
  roiPrior(e, e.mmm_roi_prior_from_estimate(estimate, standardError));
export function paidTotalPrior(e, kpiTotal, spendTotals) {
  writeInput(e, spendTotals);
  return roiPrior(e, e.mmm_paid_total_prior(kpiTotal));
}

// What a screen says of an ROI prior: the range of its middle 90% and the probability of an ROI
// above `value`; null for a prior that is not one.
export function roiPriorReading(e, { roi_mu, roi_sd }, value = 1) {
  const code = e.mmm_roi_prior_reading(roi_mu, roi_sd, value);
  if (code === -1) return null;
  const [low, high, above] = f64s(e, code);
  return { low, high, above };
}

// The `first_weekday` of a baseline without weekday columns (MODEL.md "Defaults").
export const NO_WEEKDAY = -1;

export function defaultConfig(e, nTimes, periodsPerYear) {
  const [n_knots, fourier_order, period, max_lag, season_sd, season_power, group_rho, first_weekday] = f64s(
    e,
    e.mmm_default_config(nTimes, periodsPerYear),
  );
  return { n_knots, fourier_order, period, max_lag, season_sd, season_power, group_rho, first_weekday };
}

// The periods of the year in which the KPI rises every year: [{ first, length }] in bins
// (t mod floor(periodsPerYear)).
export function recurringPeaks(e, kpi, periodsPerYear) {
  writeInput(e, kpi);
  const v = f64s(e, e.mmm_recurring_peaks(periodsPerYear));
  return Array.from({ length: v.length / 2 }, (_, i) => ({ first: v[2 * i], length: v[2 * i + 1] }));
}

// The correlation of each of `controls` with `kpi`, both as the model reads them, and whether the
// control is mostly the KPI again (MODEL.md "Reliability labels"): [{ correlation, kpiLike }].
// A correlation of a constant series is NaN.
export function controlCorrelations(e, kpi, controls) {
  if (controls.length === 0) return [];
  writeInput(e, [...kpi, ...controls.flat()]);
  const out = f64s(e, e.mmm_control_correlations(kpi.length));
  return controls.map((_, k) => ({ correlation: out[2 * k], kpiLike: out[2 * k + 1] === 1 }));
}

// How much of `series` (one value a period) repeats with the calendar (`calendar_share`): NaN
// below two years or for a constant series.
export function calendarShare(e, series, periodsPerYear) {
  writeInput(e, series);
  return f64s(e, e.mmm_calendar_share(periodsPerYear))[0];
}

// Builds the model of `model`: { kpi, controls: [series], channels: [{ variable, effect, spend,
// media, frequency?, priors?, flags? }], periodsPerYear, config?, kpiValue? }; `flags` are the
// channel's flags from the inputs (INPUT_FLAGS), which its label takes. Missing priors, config
// and keys of the config are the defaults (MODEL.md "Defaults"). A channel's `group` (a whole
// number from 0) puts it in a group of media, whose log ROIs `group_rho` correlates. Returns the
// number of parameters. `config.first_weekday` (Monday 0 to Sunday 6, the day of the week of the
// first period), or else `model.firstWeekday`, adds the weekday columns to the baseline of a model
// of days; a model may have no channels (MODEL.md "Baseline", "No channels").
export function build(e, model) {
  const T = model.kpi.length;
  writeInput(e, model.kpi);
  check(e, e.mmm_set_kpi());
  for (const series of model.controls) {
    writeInput(e, series);
    check(e, e.mmm_push_control());
  }
  const zeros = new Float64Array(T);
  for (const c of model.channels) {
    const priors = c.priors ?? defaultPriors(e, c.variable);
    writeInput(e, [...PRIOR_KEYS.map((key) => priors[key]), ...c.spend, ...c.media, ...(c.frequency ?? zeros)]);
    check(e, e.mmm_push_channel(c.variable === "reach_frequency" ? 1 : 0, c.effect === "share" ? 1 : 0, flagWord(c.flags ?? [])));
  }
  const config = model.config ?? defaultConfig(e, T, model.periodsPerYear);
  const grouped = model.channels.some((c) => c.group !== undefined);
  writeInput(e, grouped ? model.channels.map((c) => c.group ?? -1) : []);
  check(e, e.mmm_set_groups());
  return check(
    e,
    e.mmm_build(
      config.n_knots,
      config.fourier_order,
      config.period,
      config.max_lag,
      config.season_sd ?? NaN,
      config.season_power ?? NaN,
      config.group_rho ?? NaN,
      config.first_weekday ?? model.firstWeekday ?? NO_WEEKDAY,
      model.kpiValue ?? 1,
    ),
  );
}

export function quick(e) {
  return f64s(e, e.mmm_quick());
}

// A seed (a whole number below 2^53) as the two halves mmm_chain_start takes.
export function seedHalves(seed) {
  if (!Number.isSafeInteger(seed) || seed < 0) throw new RangeError("a seed is a whole number from 0 to 2^53 - 1");
  return [Math.floor(seed / 2 ** 32) | 0, seed % 2 ** 32 | 0];
}

// Runs one chain to its end, `step` transitions at a time, calling `progress(done, total)`
// between them. Returns its draws (draw by draw), its divergent transitions and its step size.
export function chain(e, { seed, chain: index, warmup, draws, targetAccept }, progress = () => {}, step = 25) {
  const [high, low] = seedHalves(seed);
  check(e, e.mmm_chain_start(high, low, index, warmup, draws, targetAccept));
  const total = warmup + draws;
  for (let remaining = total; remaining > 0; ) {
    remaining = check(e, e.mmm_chain_advance(step));
    progress(total - remaining, total);
  }
  return { draws: f64s(e, e.mmm_chain_draws()), divergent: check(e, e.mmm_chain_divergent()), step: e.mmm_chain_step() };
}

export const LEVELS = ["high", "medium", "low"];
export const FLAGS = [
  "few_active_periods",
  "low_variation",
  "collinear",
  "reported_outcome",
  "no_search_volume",
  "prior_dominated",
  "wide_interval",
  "moderate_interval",
  "not_converged",
  "divergent_transitions",
  "many_divergent_transitions",
  "seasonal_overlap",
  "season_unchecked",
  "small_effect",
  "demand_harvesting",
  "reported_kpi",
  "negative_baseline",
  "trades_off",
  "kpi_like_control",
];
const flagsOf = (word) => FLAGS.filter((_, bit) => word & (1 << bit));
// The flags from the inputs, in the order of their codes in the prepared table.
export const INPUT_FLAGS = ["reported_outcome", "no_search_volume", "demand_harvesting", "reported_kpi"];
// The flag word of `flags` (names from the inputs) for mmm_push_channel.
export function flagWord(flags) {
  let word = 0;
  for (const f of flags) {
    if (!INPUT_FLAGS.includes(f)) throw new RangeError(`engine: ${f} is not a flag from the inputs`);
    word |= 1 << FLAGS.indexOf(f);
  }
  return word;
}

// Reads a run of f64s: `take(n)` and `summaries(n)` advance through `out`.
function cursor(out) {
  let at = 0;
  const take = (n) => out.slice(at, (at += n));
  const one = () => out[at++];
  const summary = () => ({ mean: one(), q05: one(), q50: one(), q95: one() });
  const summaries = (n) => Array.from({ length: n }, summary);
  return { take, one, summary, summaries, at: () => at, end: () => at === out.length };
}

// Pools the draws of every chain ([{ draws, divergent }]) of the model built last, for the
// summary and the plans that follow.
export function pool(e, chains) {
  for (const c of chains) {
    writeInput(e, c.draws);
    check(e, e.mmm_pool_chain(c.divergent));
  }
}

// Pools the draws of every chain and summarises them with the response curves at `multipliers`
// (MODEL.md "Results", "Reliability labels").
export function summarise(e, chains, multipliers, T, C) {
  pool(e, chains);
  writeInput(e, multipliers);
  const r = cursor(f64s(e, e.mmm_summarise()));
  const M = multipliers.length;
  const baseline = r.summaries(T);
  const contributions = Array.from({ length: C }, () => r.summaries(T));
  const channels = Array.from({ length: C }, () => ({
    contribution: r.summary(),
    roi: r.summary(),
    share: r.summary(),
    marginal_roi: r.summary(),
    response_curve: r.summaries(M),
  }));
  const run = {
    data_level: LEVELS[r.one()],
    points_per_effect: r.one(),
    divergent: r.one(),
    draws: r.one(),
    flags: flagsOf(r.one()),
    kpi_like_controls: Array.from(r.take(r.one())),
  };
  const baselineShare = r.summary();
  channels.forEach((channel) => {
    channel.reliability = {
      label: LEVELS[r.one()],
      flags: flagsOf(r.one()),
      contraction: r.one(),
      interval_ratio: r.one(),
      rhat: r.one(),
      ess_bulk: r.one(),
      active_periods: r.one(),
      variation: r.one(),
      max_correlation: r.one(),
      max_correlation_with: r.one(),
    };
  });
  if (!r.end()) throw new Error("engine: the summary is longer than its layout");
  return { multipliers: [...multipliers], baseline, contributions, baseline_share: baselineShare, channels, run };
}

// The layers of the pooled chains after `summarise` (MODEL.md "Layers"): `groupOf` gives each of
// the `C` channels its group, -1 for none. The pooled ROI of each group and of every channel, the
// lowest label of the channels with spend, and per channel its trade-off with its group.
export function layers(e, groupOf, C) {
  writeInput(e, groupOf);
  const r = cursor(f64s(e, e.mmm_layers()));
  const groups = Math.max(-1, ...groupOf) + 1;
  const pooled = r.summaries(groups);
  const all = { roi: r.summary(), label: LEVELS[r.one()] };
  const channels = Array.from({ length: C }, () => ({ correlation: r.one(), partner: r.one(), trades_off: r.one() === 1 }));
  if (!r.end()) throw new Error("engine: the layers are longer than their layout");
  return { groups: pooled, all, channels };
}

// Reads `bytes` (UTF-8) as CSV and keeps it; returns its shape, header and first `preview` rows.
export function readCsv(e, utf8, delimiter = null, preview = 20) {
  writeBytes(e, utf8);
  const [d, rows, columns, skipped_lines, padded_rows, trimmed_rows] = f64s(e, e.mmm_read_csv(delimiter === null ? 0 : delimiter.codePointAt(0)));
  const u = new Unpacker(bytes(e, e.mmm_csv_rows(0, preview + 1)));
  const shown = u.list((row) => row.list((cell) => cell.string()));
  return { delimiter: String.fromCodePoint(d), rows, columns, skipped_lines, padded_rows, trimmed_rows, header: shown[0], preview: shown.slice(1) };
}

function badCells(r) {
  const bad_count = r.one();
  return { bad_count, bad_rows: Array.from(r.take(r.one())) };
}

// Column `column` of the kept file as numbers: NaN for a blank or a bad cell.
export function readNumbers(e, column) {
  const r = cursor(f64s(e, e.mmm_read_numbers(column)));
  return { values: r.take(r.one()), ...badCells(r) };
}

// Column `column` of the kept file as dates.
export function readDates(e, column) {
  const r = cursor(f64s(e, e.mmm_read_dates(column)));
  const n = r.one();
  const kinds = Array.from(r.take(n), (k) => (k === 1 ? "month" : "day"));
  const days = Array.from(r.take(n));
  const bad = badCells(r);
  const g = r.one();
  return { kinds, days, ...bad, granularity: g < 0 ? null : GRANULARITIES[g] };
}

// The long rows of the kept file split by its column `column`, from their days and values.
export function split(e, column, days, values, groups = []) {
  const p = new Packer().i32s(days).f64s(Array.from(values, (v) => v ?? NaN)).i32(groups.length);
  for (const [value, channel] of groups) p.string(value).string(channel);
  writeBytes(e, p.bytes());
  const u = new Unpacker(bytes(e, e.mmm_split(column)));
  const names = u.list((s) => s.string());
  const sortedDays = u.i32s();
  return { names, days: sortedDays, series: names.map(() => u.f64s()) };
}

// The distinct values of column `column` of the file read last, with the total of `values` over each.
export function splitValues(e, column, values) {
  writeBytes(e, new Packer().f64s(Array.from(values, (v) => v ?? NaN)).bytes());
  const u = new Unpacker(bytes(e, e.mmm_split_values(column)));
  const names = u.list((s) => s.string());
  return { names, totals: u.f64s() };
}

export const ROLES = ["kpi", "spend", "media", "reach", "frequency", "control"];
export const GRANULARITIES = ["day", "week", "month"];

export function packSpec(spec) {
  const p = new Packer();
  p.i32(spec.sources.length);
  for (const s of spec.sources) {
    p.string(s.name).u8(ROLES.indexOf(s.role)).u8(GRANULARITIES.indexOf(s.granularity));
    p.i32s(s.days).f64s(Array.from(s.values, (v) => v ?? NaN));
  }
  p.i32(spec.channels.length);
  for (const c of spec.channels) {
    p.string(c.name).i32(c.spend.length);
    for (const s of c.spend) p.string(s);
    p.i32(c.media.length);
    for (const s of c.media) p.string(s);
    p.optionString(c.reach).optionString(c.frequency);
    p.string(c.kind).flag(c.outcome);
  }
  p.i32(spec.controls.length);
  for (const c of spec.controls) p.string(c.source).flag(c.mean).flag(c.search_volume);
  p.i32(spec.intervals.length);
  for (const i of spec.intervals) {
    p.string(i.name).i32(i.ranges.length);
    i.ranges.forEach(([first, last]) => p.i32(first).i32(last));
  }
  p.flag(spec.kpi_outcome === true);
  p.flag(spec.daily === true);
  return p.bytes();
}

export function unpackPrepared(bytesOf) {
  const u = new Unpacker(bytesOf);
  const table = {
    period: GRANULARITIES[u.u8()],
    periods_per_year: u.f64(),
    starts: u.i32s(),
    kpi: u.f64s(),
    channels: u.list((c) => ({
      name: c.string(),
      variable: c.u8() === 1 ? "reach_frequency" : "media",
      effect: c.u8() === 1 ? "share" : "roi",
      spend: c.f64s(),
      media: c.f64s(),
      frequency: c.flag() ? c.f64s() : null,
      flags: c.list((f) => {
        const flag = INPUT_FLAGS[f.u8()];
        if (flag === undefined) throw new Error("engine: an unknown flag in the prepared table");
        return flag;
      }),
      delivery_without_spend: c.i32s(),
      spend_without_delivery: c.i32s(),
    })),
    controls: u.list((c) => ({ name: c.string(), values: c.f64s() })),
    left_out: u.list((s) => s.string()),
    dropped_days: u.list((d) => ({ source: d.string(), days: d.i32() })),
    spread: u.list((s) => s.string()),
    overlap_days: u.list((o) => ({ channel: o.string(), role: o.u8() === 2 ? "media" : "spend", days: o.i32() })),
  };
  if (!u.atEnd) throw new Error("engine: the prepared table is longer than its layout");
  return table;
}

// The model's table from the sources of a project (FORMATS.md "Data preparation").
export function prepare(e, spec) {
  writeBytes(e, packSpec(spec));
  return unpackPrepared(bytes(e, e.mmm_prepare()));
}

// The engine's limits (`mmm_limits`), named as npm's LIMITS.
export function limits(e) {
  const v = f64s(e, e.mmm_limits());
  const names = ["fileBytes", "rows", "columns", "fieldLength", "cells", "firstYear", "lastYear", "minPeriods", "maxSplitChannels", "minActivePeriods", "intervalMedium", "intervalLow", "maxDivergentShare", "minPointsPerEffect", "maxSplitValues", "seasonOverlap", "minEffectShare", "eventPaceDays", "eventChecks", "eventCheckBand", "eventChecksLow", "daysPerYear", "eventCheckWidth", "kpiLikeCorrelation", "eventUsualChange"];
  if (v.length !== names.length) throw new Error(`mbt-mmm: the engine's limits are not ${names.length} numbers`);
  return Object.fromEntries(names.map((name, i) => [name, v[i]]));
}

// How far each channel may move from its present spend, as a fraction of it, and the number of
// steps, when a reallocation does not say (MODEL.md "Budget reallocation").
export function defaultReallocation(e) {
  const [range, steps] = f64s(e, e.mmm_default_reallocation());
  return { range, steps };
}

// Reallocates the budget over the pooled draws of a model of `C` channels: `budget` (by default
// the present total), `lower` and `upper` (multiples of each channel's present spend, both or
// neither), `steps`.
export function reallocate(e, C, { budget = null, lower = null, upper = null, steps = null } = {}) {
  if ((lower === null) !== (upper === null)) throw new RangeError("engine: lower and upper bounds go together");
  writeInput(e, lower === null ? [] : [...lower, ...upper]);
  const r = cursor(f64s(e, e.mmm_reallocate(budget ?? NaN, steps ?? defaultReallocation(e).steps)));
  const used = r.one();
  const before = r.take(C);
  const after = r.take(C);
  const taken = r.take(C);
  const [contributionBefore, contributionAfter, roiAfter] = [r.summaries(C), r.summaries(C), r.summaries(C)];
  const found = {
    budget: used,
    channels: Array.from({ length: C }, (_, i) => ({
      spend_before: before[i],
      spend_after: after[i],
      steps: taken[i],
      contribution_before: contributionBefore[i],
      contribution_after: contributionAfter[i],
      roi_after: roiAfter[i],
    })),
    total_before: r.summary(),
    total_after: r.summary(),
    uplift: r.summary(),
  };
  if (!r.end()) throw new Error("engine: the reallocation is longer than its layout");
  return found;
}

// Writes a plan into the input as `mmm_forecast` and `mmm_next_move` read it.
function writePlan(e, K, C, plan) {
  writeInput(e, planValues(K, C, plan));
}

// A plan as the values `mmm_forecast` reads.
function planValues(K, C, { horizon, controls, media, frequency }) {
  const H = horizon;
  const series = (values, what) => {
    if (values.length !== H) throw new RangeError(`engine: ${what} is not ${H} periods long`);
    return Array.from(values);
  };
  if (controls.length !== K || media.length !== C || (frequency !== null && frequency.length !== C)) {
    throw new RangeError("engine: a plan has one series per control and per channel");
  }
  const zeros = new Array(H).fill(0);
  return [
    ...controls.flatMap((values) => (values === null ? [0, ...zeros] : [1, ...series(values, "a control's plan")])),
    ...media.flatMap((values) => series(values, "a channel's plan")),
    ...(frequency ?? new Array(C).fill(null)).flatMap((values) => (values === null ? zeros : series(values, "a frequency plan"))),
  ];
}

// The KPI over `horizon` periods after the data, from the pooled draws of a model of `K` controls
// and `C` channels (MODEL.md "Forecast"). `controls`: per control its `horizon` planned values, or
// null for its mean; `media`: per channel its planned variable; `frequency`: per channel its
// planned frequency, or null for a channel without reach and frequency; `noiseSeed` (a whole
// number below 2^53) adds the observation noise to give the predicted KPI.
export function forecast(e, K, C, { horizon, controls, media, frequency = null, noiseSeed = null }) {
  const H = horizon;
  writePlan(e, K, C, { horizon, controls, media, frequency });
  const [high, low] = noiseSeed === null ? [0, 0] : seedHalves(noiseSeed);
  const r = cursor(f64s(e, e.mmm_forecast(H, noiseSeed === null ? 0 : 1, high, low)));
  const assumed = Array.from(r.take(K), (flag) => flag === 1);
  const found = {
    assumed,
    baseline: r.summaries(H),
    contributions: Array.from({ length: C }, () => r.summaries(H)),
    expected: r.summaries(H),
    channel_totals: r.summaries(C),
    uplift: r.summary(),
    expected_total: r.summary(),
    predicted: r.summaries(H),
    predicted_total: r.summary(),
  };
  if (!r.end()) throw new Error("engine: the forecast is longer than its layout");
  // Without a seed the engine writes NaN in their place.
  if (noiseSeed === null) {
    found.predicted = null;
    found.predicted_total = null;
  }
  return found;
}

// The flags of a next move, in the order of their bits (MODEL.md "Next move").
const NEXT_MOVE_FLAGS = ["few_effective_draws", "form_changes"];

// How much the interval of each channel's effect would narrow if the periods of `plan` were
// observed, from the pooled draws (MODEL.md "Next move"): the plan as `forecast` takes it, and the
// seed of the KPIs simulated for it. Per channel the ratio of the width after to before; the
// effective draws and the draws; the flags; and the highest label they allow.
export function nextMove(e, K, C, { horizon, controls, media, frequency = null, seed }) {
  writePlan(e, K, C, { horizon, controls, media, frequency });
  const [high, low] = seedHalves(seed);
  const r = cursor(f64s(e, e.mmm_next_move(horizon, high, low)));
  const ratio = Array.from(r.take(C));
  const [effective_draws, draws, bits, cap] = r.take(4);
  if (!r.end()) throw new Error("engine: the next move is longer than its layout");
  return {
    ratio,
    effective_draws,
    draws,
    flags: NEXT_MOVE_FLAGS.filter((_, b) => (bits >> b) & 1),
    cap: LEVELS[cap],
  };
}

// The evaluation of an event from the pooled draws of a model of `K` controls and `C` channels
// fitted on the days before it (MODEL.md "Evaluation of an event"): the plan of its days as
// `forecast` takes it, the `actual` KPI of those days, the `segments` ([first, days]) to read and
// the seed of the predicted KPI. Per segment its first day, its days, the actual KPI over them
// and the summaries of the baseline, the multiplier and the uplift.
export function eventEffect(e, K, C, { horizon, controls, media, frequency = null, actual, segments, seed }) {
  if (actual.length !== horizon) throw new RangeError(`engine: the actual KPI is not ${horizon} periods long`);
  writeInput(e, [...planValues(K, C, { horizon, controls, media, frequency }), ...Array.from(actual), ...segments.flat()]);
  const [high, low] = seedHalves(seed);
  const r = cursor(f64s(e, e.mmm_event_effect(horizon, segments.length, high, low)));
  const found = segments.map(() => {
    const [first, days, actualTotal] = r.take(3);
    return { first, days, actual: actualTotal, baseline: r.summary(), multiplier: r.summary(), uplift: r.summary() };
  });
  if (!r.end()) throw new Error("engine: the evaluation of an event is longer than its layout");
  return found;
}

// The pace of `series` before day `start`: its mean over the days before it that the engine's
// rule takes (MODEL.md "Evaluation of an event").
export function eventPace(e, series, start) {
  writeInput(e, Array.from(series));
  return f64s(e, e.mmm_event_pace(start))[0];
}

// The first days of the check windows of the event of `length` days from day `start`, the latest
// first, clear of the `declared` periods ([first, days]) (MODEL.md "Evaluation of an event").
export function checkWindows(e, start, length, declared, periodsPerYear) {
  writeInput(e, declared.flat());
  return Array.from(f64s(e, e.mmm_check_windows(start, length, periodsPerYear)));
}

// The flags of the label of an evaluated event, in the order of their bits (MODEL.md
// "Reliability labels").
export const EVENT_FLAGS = ["short_history", "no_check_windows", "check_windows_off", "check_windows_wide", "kpi_like_control"];

// The label of an event evaluated on `nTimes` days, from the [q05, q95] of the multiplier of each
// of its check windows: { label, flags, off }. `kpiLike`: a control of the event's model is mostly
// the KPI again over the days fitted (controlCorrelations).
export function eventLabel(e, nTimes, periodsPerYear, checks, kpiLike = false) {
  writeInput(e, checks.flat());
  const [label, bits, off] = f64s(e, e.mmm_event_label(nTimes, periodsPerYear, kpiLike ? 1 : 0));
  return { label: LEVELS[label], flags: EVENT_FLAGS.filter((_, b) => (bits >> b) & 1), off };
}

// What the pooled draws of a model of `C` channels say about `spans` ([first, periods]) of its data
// (MODEL.md "Results over a span"): per span its first period, its periods, its KPI, each
// channel's spend in it, the baseline in it, and per channel the contribution in it, the
// contribution of its activity, its ROI and its share.
export function spans(e, C, spans) {
  writeInput(e, spans.flat());
  const r = cursor(f64s(e, e.mmm_spans()));
  const found = spans.map(() => {
    const [first, periods, kpi] = r.take(3);
    const spend = Array.from(r.take(C));
    const baseline = r.summary();
    const channels = Array.from({ length: C }, () => ({ contribution: r.summary(), activity: r.summary(), roi: r.summary(), share: r.summary() }));
    return { first, periods, kpi, spend, baseline, channels };
  });
  if (!r.end()) throw new Error("engine: the spans are longer than their layout");
  return found;
}

// The response curves of the pooled draws over the set of `periods` at `multipliers` (MODEL.md
// "Response curves over periods"): per channel with spend in the set, its index, its spend in the
// set, the end of the spend seen (the multiplier past which a period of the set passes the
// largest of the data) and per multiplier the curve and the next unit's return.
export function periodCurves(e, periods, multipliers) {
  writeInput(e, [...periods, ...multipliers]);
  const out = f64s(e, e.mmm_period_curves(periods.length));
  const r = cursor(out);
  const found = [];
  while (r.at() < out.length) {
    const [channel, spend, boundary] = r.take(3);
    const points = multipliers.map(() => ({ curve: r.summary(), marginal: r.summary() }));
    found.push({ channel, spend, boundary, curve: points.map((p) => p.curve), marginal: points.map((p) => p.marginal) });
  }
  if (!r.end()) throw new Error("engine: the curves do not fit their layout");
  return found;
}

// New amounts tried over the set of `periods`, `multipliers` one per channel (MODEL.md "Response
// curves over periods", "Trying amounts"): per channel with spend in the set its index, spend in
// the set, end of the spend seen, multiplier, curve, change and next unit's return; and the total
// change, summed draw by draw, with the present and tried spend of those channels together.
export function periodTrial(e, periods, multipliers) {
  writeInput(e, [...periods, ...multipliers]);
  const out = f64s(e, e.mmm_period_trial(periods.length));
  // The channels, then the total change (a summary) and the present and tried spend.
  const tail = 6;
  if (out.length < tail || (out.length - tail) % 16 !== 0) throw new Error("engine: the trial does not fit its layout");
  const r = cursor(out);
  const channels = [];
  while (r.at() < out.length - tail) {
    const [channel, spend, boundary, multiplier] = r.take(4);
    channels.push({ channel, spend, boundary, multiplier, curve: r.summary(), change: r.summary(), marginal: r.summary() });
  }
  const total = r.summary();
  const [spend, tried] = r.take(2);
  if (!r.end()) throw new Error("engine: the trial does not fit its layout");
  return { channels, total, spend, tried };
}

function metricsOf(values) {
  const [r2, mape, mape_excluded, wmape] = values;
  return { r2, mape, mape_excluded, wmape };
}

// The fit of the pooled draws over the data: the mean expected KPI in each period and its metrics
// (MODEL.md "Model comparison").
export function fit(e, T) {
  const out = f64s(e, e.mmm_fit());
  return { fitted: out.slice(0, T), metrics: metricsOf(out.slice(T)) };
}

// R², MAPE, the periods MAPE leaves out and wMAPE of `fitted` against `actual`.
export function fitMetrics(e, actual, fitted) {
  if (actual.length !== fitted.length) throw new RangeError("engine: the actual and the fitted KPI differ in length");
  writeInput(e, [...actual, ...fitted]);
  return metricsOf(f64s(e, e.mmm_fit_metrics()));
}

// The number of last periods of `nTimes` held out to compare models.
export function holdoutLength(e, nTimes) {
  return check(e, e.mmm_holdout_length(nTimes));
}
