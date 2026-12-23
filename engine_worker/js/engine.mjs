// The engine's exports as functions of plain values (docs/dev/FORMATS.md "Engine exports"): the
// layouts each export reads and writes, written and read in one place for the worker and the
// tests. Uses nothing but the web platform.
import { Packer, Unpacker, readBytes, readOutput, writeBytes, writeInput } from "./host.mjs";

// Names the engine gives by position: levels, the bits of its flag words, roles, granularities and
// the codes of the flags from the inputs (engine_worker/codes.mbt; npm/src/names.ts types them).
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
  "no_geo_variation",
];
export const INPUT_FLAGS = ["reported_outcome", "no_search_volume", "demand_harvesting", "reported_kpi"];
// The flag `prepareGeo` gives a channel without a series per geo (FORMATS.md "Geography"). It is not
// one of INPUT_FLAGS: the engine's labels do not read it, and `buildGeo` leaves it out.
export const NATIONAL_ONLY = "national_only";
export const NEXT_MOVE_FLAGS = ["few_effective_draws", "form_changes"];
export const EVENT_FLAGS = ["short_history", "no_check_windows", "check_windows_off", "check_windows_wide", "kpi_like_control"];
export const ROLES = ["kpi", "spend", "media", "reach", "frequency", "control"];
export const GRANULARITIES = ["day", "week", "month"];
// The order of the fields of a channel's priors (MODEL.md "Priors").
export const PRIOR_KEYS = ["roi_mu", "roi_sd", "share_a", "share_b", "alpha_a", "alpha_b", "ec_mu", "ec_sd", "slope_mu", "slope_sd"];

// The `first_weekday` of a baseline without weekday columns (MODEL.md "Defaults").
const NO_WEEKDAY = -1;
// The value of one unit of the KPI when the model does not say: a KPI in currency.
const CURRENCY_KPI_VALUE = 1;
// The data rows `readCsv` returns as text when it is not told.
export const CSV_PREVIEW_ROWS = 20;
// The transitions of a chain between two calls of its progress.
const CHAIN_STEP = 25;

const ERRORS = {
  [-1]: "input",
  [-2]: "data",
  [-3]: "channel",
  [-4]: "scale",
  [-5]: "knots",
  [-6]: "output",
  [-7]: "plan",
  [-8]: "csv",
  [-9]: "prepare",
  [-10]: "national_per_capita",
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
        : prepareDetail(u);
  }
  throw new EngineError(name, detail);
}

// The detail of ERROR_PREPARE; `geos` is there only when the refusal names some.
function prepareDetail(u) {
  const detail = { kind: u.string(), source: u.string(), count: u.i32(), days: u.i32s() };
  const geos = u.strings();
  return geos.length > 0 ? { ...detail, geos } : detail;
}

const f64s = (e, code) => readOutput(e, check(e, code));
const bytes = (e, code) => readBytes(e, check(e, code));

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

// Builds `model` (npm's `Model` with plain arrays; FORMATS.md "Engine exports", `mmm_build`), what
// it leaves out taking MODEL.md "Defaults". Returns the number of parameters.
export function build(e, model) {
  const T = model.kpi.length;
  writeInput(e, model.kpi);
  check(e, e.mmm_set_kpi());
  for (const series of model.controls) {
    writeInput(e, series);
    check(e, e.mmm_push_control());
  }
  const zeros = new Float64Array(T);
  const H = historyLength(model.channels);
  for (const c of model.channels) {
    const media = withHistory([c.media], c.mediaHistory, H);
    const frequency = withHistory([c.frequency ?? zeros], c.frequencyHistory, H);
    writeInput(e, [...priorsOf(e, c), ...c.spend, ...media, ...frequency]);
    check(e, e.mmm_push_channel(...channelCodes(c), H));
  }
  return buildPushed(e, model, T);
}

// A geo series (MODEL.md "Geography"): one series of T values that every geo reads, or one per
// geo, in the order of the KPI's geos.
export const isPerGeo = (series) => typeof series[0] === "object" && series[0] !== null;

export const rowsOf = (series) => (isPerGeo(series) ? series : [series]);

// The most periods of media before the KPI any of the channels comes with.
const historyLength = (channels) =>
  Math.max(0, ...channels.flatMap((c) => [c.mediaHistory, c.frequencyHistory]).flatMap((h) => rowsOf(h ?? []).map((row) => row.length)));

// The values of `rows`, each after its row of `history` (a geo series, or none) and the zeros in
// front of it that make every channel's as long as `H` (FORMATS.md "Engine exports").
function withHistory(rows, history, H) {
  const past = history?.length > 0 ? rowsOf(history) : rows.map(() => []);
  if (past.length !== rows.length) {
    throw new RangeError(`engine: the media before the KPI has ${past.length} rows for a series of ${rows.length}`);
  }
  return rows.flatMap((row, g) => [...new Float64Array(H - past[g].length), ...past[g], ...row]);
}

// The rows of geo series `series`, each checked to have `T` values.
function checkedRows(series, G, T) {
  const rows = rowsOf(series);
  if (rows.length !== (isPerGeo(series) ? G : 1) || rows.some((row) => row.length !== T)) {
    throw new RangeError(`engine: a geo series has ${G} rows of ${T} values, or one row of ${T}`);
  }
  return rows;
}

const geoValues = (series, G, T) => checkedRows(series, G, T).flatMap((row) => Array.from(row));

// Builds a geo model of two or more geos as `build` builds a national one (FORMATS.md "Engine
// exports", `mmm_set_geo_kpi`): the KPI per geo, the populations, each control and channel a geo
// series. Returns the number of parameters.
export function buildGeo(e, model) {
  const G = model.kpi.length;
  const T = model.kpi[0]?.length ?? 0;
  writeInput(e, geoValues(model.kpi, G, T));
  check(e, e.mmm_set_geo_kpi(G));
  writeInput(e, model.population);
  check(e, e.mmm_set_population());
  model.controls.forEach((series, k) => {
    writeInput(e, geoValues(series, G, T));
    check(e, e.mmm_push_geo_control(isPerGeo(series) ? 0 : 1, controlKind(model, k)));
  });
  const H = historyLength(model.channels);
  for (const c of model.channels) {
    const national = !isPerGeo(c.spend);
    const frequency = c.frequency ?? (national ? new Float64Array(T) : Array.from({ length: G }, () => new Float64Array(T)));
    const series = [c.spend, c.media, frequency];
    if (series.some((s) => isPerGeo(s) === national)) throw new RangeError("engine: a channel's series are all national or all per geo");
    const [spend, media, times] = series.map((s) => checkedRows(s, G, T));
    writeInput(e, [
      ...priorsOf(e, c),
      ...spend.flatMap((row) => Array.from(row)),
      ...withHistory(media, c.mediaHistory, H),
      ...withHistory(times, c.frequencyHistory, H),
    ]);
    const flags = (c.flags ?? []).filter((flag) => flag !== NATIONAL_ONLY);
    check(e, e.mmm_push_geo_channel(...channelCodes({ ...c, flags }), national ? 1 : 0, H));
  }
  return buildPushed(e, model, T);
}

// How the engine reads control `k` of a geo model (`mmm_push_geo_control`).
function controlKind(model, k) {
  const [perCapita, mean] = [model.controlsPerCapita?.[k], model.controlsMean?.[k]];
  if (perCapita && mean) throw new RangeError(`engine: control ${k} is a mean: it cannot be per capita`);
  return perCapita ? 1 : mean ? 2 : 0;
}

const priorsOf = (e, c) => {
  const priors = c.priors ?? defaultPriors(e, c.variable);
  return PRIOR_KEYS.map((key) => priors[key]);
};

const channelCodes = (c) => [c.variable === "reach_frequency" ? 1 : 0, c.effect === "share" ? 1 : 0, flagWord(c.flags ?? [])];

// Sets the groups of the pushed channels and builds the model with its config.
function buildPushed(e, model, T) {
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
      model.kpiValue ?? CURRENCY_KPI_VALUE,
    ),
  );
}

export function quick(e) {
  return f64s(e, e.mmm_quick());
}

// A seed (a whole number below 2^53) as the two halves mmm_chain_start takes.
function seedHalves(seed) {
  if (!Number.isSafeInteger(seed) || seed < 0) throw new RangeError("a seed is a whole number from 0 to 2^53 - 1");
  return [Math.floor(seed / 2 ** 32) | 0, seed % 2 ** 32 | 0];
}

// Runs one chain to its end, calling `progress(done, total)` every `step` transitions. Returns its
// draws (draw by draw), its divergent transitions and its step size.
export function chain(e, { seed, chain: index, warmup, draws, targetAccept }, progress = () => {}, step = CHAIN_STEP) {
  const [high, low] = seedHalves(seed);
  check(e, e.mmm_chain_start(high, low, index, warmup, draws, targetAccept));
  const total = warmup + draws;
  for (let remaining = total; remaining > 0; ) {
    remaining = check(e, e.mmm_chain_advance(step));
    progress(total - remaining, total);
  }
  return { draws: f64s(e, e.mmm_chain_draws()), divergent: check(e, e.mmm_chain_divergent()), step: e.mmm_chain_step() };
}

const flagsOf = (word) => FLAGS.filter((_, bit) => word & (1 << bit));
// The flag word of `flags` (names from the inputs) for mmm_push_channel.
export function flagWord(flags) {
  let word = 0;
  for (const f of flags) {
    if (!INPUT_FLAGS.includes(f)) throw new RangeError(`engine: ${f} is not a flag from the inputs`);
    word |= 1 << FLAGS.indexOf(f);
  }
  return word;
}

// The f64s of a summary: its mean and its 5%, 50% and 95% points.
const SUMMARY_LENGTH = 4;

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
// (MODEL.md "Results", "Reliability labels"); those of the country for a geo model.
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
  run.media_history = r.one();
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
      points_per_effect: r.one(),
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
export function readCsv(e, utf8, delimiter = null, preview = CSV_PREVIEW_ROWS) {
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

// Forgets the kept file.
export function dropCsv(e) {
  e.mmm_drop_csv();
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

// Appends pairs of a name and the one it is put in.
function packPairs(p, pairs) {
  p.i32(pairs.length);
  for (const [name, target] of pairs) p.string(name).string(target);
  return p;
}

const packRows = (days, values, groups) => packPairs(new Packer().i32s(days).f64s(Array.from(values, (v) => v ?? NaN)), groups).bytes();

// The long rows of the kept file split by its column `column`, from their days and values.
export function split(e, column, days, values, groups = []) {
  writeBytes(e, packRows(days, values, groups));
  const u = new Unpacker(bytes(e, e.mmm_split(column)));
  const names = u.strings();
  const sortedDays = u.i32s();
  return { names, days: sortedDays, series: names.map(() => u.f64s()) };
}

// The geos of column `column` of the kept file in the order they appear, and the index of each data
// row's geo among them: the `geos` of a source of `prepareGeo`.
export function readGeos(e, column) {
  const u = new Unpacker(bytes(e, e.mmm_read_geos(column)));
  return { names: u.strings(), index: u.i32s() };
}

// The long rows of the kept file split by its column `column` and by its geo column `geoColumn`:
// per name its rows, one per day and geo (`geos` as `readGeos` gives them, a blank value NaN).
export function splitGeos(e, column, geoColumn, days, values, groups = []) {
  writeBytes(e, packRows(days, values, groups));
  const u = new Unpacker(bytes(e, e.mmm_split_geos(column, geoColumn)));
  const names = u.strings();
  const geos = u.strings();
  return { names, series: names.map(() => ({ days: u.i32s(), geos: { names: geos, index: u.i32s() }, values: u.f64s() })) };
}

// The distinct values of column `column` of the file read last, with the total of `values` over each.
export function splitValues(e, column, values) {
  writeBytes(e, new Packer().f64s(Array.from(values, (v) => v ?? NaN)).bytes());
  const u = new Unpacker(bytes(e, e.mmm_split_values(column)));
  const names = u.strings();
  return { names, totals: u.f64s() };
}

export function packSpec(spec) {
  const p = new Packer();
  putSpec(p, spec);
  return p.bytes();
}

function putSpec(p, spec) {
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
}

// The packed input of mmm_prepare_geo: `packSpec`'s, then the `geos` of each source (null for a file
// without a geo column), the population table, the pairs of `groups` and `country`.
export function packGeoSpec(spec) {
  const p = new Packer();
  putSpec(p, spec);
  for (const { geos } of spec.sources) {
    p.flag(geos != null);
    if (geos != null) p.strings(geos.names).i32s(geos.index);
  }
  p.strings(spec.population.geos).f64s(Array.from(spec.population.values, (v) => v ?? NaN));
  packPairs(p, spec.groups);
  p.flag(spec.country === true);
  return p.bytes();
}

export function unpackPrepared(bytesOf) {
  const u = new Unpacker(bytesOf);
  const table = takePrepared(u);
  checkEnd(u);
  return table;
}

function checkEnd(u) {
  if (!u.atEnd) throw new Error("engine: the prepared table is longer than its layout");
}

function takePrepared(u) {
  return {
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
      media_history: c.f64s(),
      ...(c.flag() ? { frequency: c.f64s(), frequency_history: c.f64s() } : { frequency: null, frequency_history: null }),
      flags: c.list((f) => {
        const flag = INPUT_FLAGS[f.u8()];
        if (flag === undefined) throw new Error("engine: an unknown flag in the prepared table");
        return flag;
      }),
      delivery_without_spend: c.i32s(),
      spend_without_delivery: c.i32s(),
    })),
    controls: u.list((c) => ({ name: c.string(), values: c.f64s() })),
    left_out: u.strings(),
    dropped_days: u.list((d) => ({ source: d.string(), days: d.i32() })),
    spread: u.strings(),
    overlap_days: u.list((o) => ({ channel: o.string(), role: o.u8() === 2 ? "media" : "spend", days: o.i32() })),
  };
}

// The packed output of mmm_prepare_geo. In the table of a geo model the KPI is one row per geo, and
// every other series one row per geo or, when national, one series: as `buildGeo` takes them.
function unpackPreparedGeo(bytesOf) {
  const u = new Unpacker(bytesOf);
  const head = {
    geos: u.strings(),
    population: u.f64s(),
    ignored_population: u.strings(),
    ignored_population_count: u.i32(),
    absent_geos: u.list((a) => ({ source: a.string(), geos: a.strings() })),
  };
  const nationalOnly = u.i32s();
  const table = takePrepared(u);
  checkEnd(u);
  if (head.geos.length === 0) return { ...head, table };
  const rows = (series, national) => {
    if (series === null || national) return series;
    const n = series.length / head.geos.length;
    return head.geos.map((_, g) => series.slice(g * n, (g + 1) * n));
  };
  return {
    ...head,
    table: {
      ...table,
      kpi: rows(table.kpi, false),
      channels: table.channels.map((c, i) => {
        const national = nationalOnly.includes(i);
        return {
          ...c,
          spend: rows(c.spend, national),
          media: rows(c.media, national),
          media_history: rows(c.media_history, national),
          frequency: rows(c.frequency, national),
          frequency_history: rows(c.frequency_history, national),
          flags: national ? [...c.flags, NATIONAL_ONLY] : c.flags,
        };
      }),
      controls: table.controls.map((c) => ({ ...c, values: rows(c.values, c.values.length === table.starts.length) })),
    },
  };
}

// The model's table from the sources of a project (FORMATS.md "Data preparation").
export function prepare(e, spec) {
  writeBytes(e, packSpec(spec));
  return unpackPrepared(bytes(e, e.mmm_prepare()));
}

// The table of a project with a geo column, that of a geo model or, for `country` or a single geo, the
// national one with no `geos` (FORMATS.md "Geography").
export function prepareGeo(e, spec) {
  writeBytes(e, packGeoSpec(spec));
  const found = unpackPreparedGeo(bytes(e, e.mmm_prepare_geo()));
  // The controls of the project come first in the table, in its order; the declared periods follow.
  if (found.geos.length > 0) found.table.controls.forEach((c, k) => (c.mean = spec.controls[k]?.mean ?? false));
  return found;
}

// The engine's limits (`mmm_limits`), named as npm's LIMITS.
export function limits(e) {
  const v = f64s(e, e.mmm_limits());
  const names = ["fileBytes", "rows", "columns", "fieldLength", "cells", "firstYear", "lastYear", "minPeriods", "maxSplitChannels", "minActivePeriods", "intervalMedium", "intervalLow", "maxDivergentShare", "minPointsPerEffect", "maxSplitValues", "seasonOverlap", "minEffectShare", "eventPaceDays", "eventChecks", "eventCheckBand", "eventChecksLow", "daysPerYear", "eventCheckWidth", "kpiLikeCorrelation", "eventUsualChange", "maxGeos"];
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

// The KPI over the periods of a plan (npm's `Plan`) after the data, from the pooled draws of a
// model of `K` controls and `C` channels (MODEL.md "Forecast"). A geo model's plan is the country's;
// it cannot plan a control with a series per geo (null, its mean).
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

// How much the interval of each channel's effect would narrow if the periods of a plan (as
// `forecast` takes it, with the `seed` of the KPIs simulated) were observed (MODEL.md "Next move").
// Not of a geo model, which the engine refuses.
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

// The `segments` ([first, days]) of an event read from the pooled draws of the model of the days
// before it (MODEL.md "Evaluation of an event"): the plan of its days as `forecast` takes it, with
// the `actual` KPI of those days and the `seed` of the predicted KPI.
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

// The label of an event evaluated on `nTimes` days, from the [q05, q95] of the multiplier of each
// of its check windows: { label, flags, off }. `kpiLike`: a control of the event's model is mostly
// the KPI again over the days fitted (controlCorrelations).
export function eventLabel(e, nTimes, periodsPerYear, checks, kpiLike = false) {
  writeInput(e, checks.flat());
  const [label, bits, off] = f64s(e, e.mmm_event_label(nTimes, periodsPerYear, kpiLike ? 1 : 0));
  return { label: LEVELS[label], flags: EVENT_FLAGS.filter((_, b) => (bits >> b) & 1), off };
}

// What the pooled draws of a model of `C` channels say about `spans` ([first, periods]) of its data
// (MODEL.md "Results over a span").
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

// The response curves of the pooled draws over the set of `periods` at `multipliers`, per channel
// with spend in the set (MODEL.md "Response curves over periods").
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

// The f64s `mmm_period_trial` writes per channel (index, spend, boundary, multiplier and three
// summaries), and after the channels (the total change and the present and tried spend).
const TRIAL_CHANNEL = 4 + 3 * SUMMARY_LENGTH;
const TRIAL_TOTAL = SUMMARY_LENGTH + 2;

// New amounts tried over the set of `periods`, `multipliers` one per channel (MODEL.md "Response
// curves over periods", "Trying amounts").
export function periodTrial(e, periods, multipliers) {
  writeInput(e, [...periods, ...multipliers]);
  const out = f64s(e, e.mmm_period_trial(periods.length));
  if (out.length < TRIAL_TOTAL || (out.length - TRIAL_TOTAL) % TRIAL_CHANNEL !== 0) throw new Error("engine: the trial does not fit its layout");
  const r = cursor(out);
  const channels = [];
  while (r.at() < out.length - TRIAL_TOTAL) {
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

// The mean expected KPI of the pooled draws over the periods after the data, from `actual`, a model
// of those periods with the controls and channels of the model built (MODEL.md "Model comparison").
export function heldOut(e, actual) {
  const perGeo = isPerGeo(actual.kpi);
  const G = perGeo ? actual.kpi.length : 1;
  const H = perGeo ? actual.kpi[0].length : actual.kpi.length;
  const values = (series) => geoValues(series, G, H);
  writeInput(e, [
    ...actual.controls.flatMap(values),
    ...actual.channels.flatMap((c) => [...values(c.media), ...(c.frequency ? values(c.frequency) : rowsOf(c.media).flatMap(() => new Array(H).fill(0)))]),
  ]);
  return f64s(e, e.mmm_held_out(H));
}

// The number of last periods of `nTimes` held out to compare models.
export function holdoutLength(e, nTimes) {
  return check(e, e.mmm_holdout_length(nTimes));
}
