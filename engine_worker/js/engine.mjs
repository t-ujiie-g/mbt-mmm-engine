// The engine's exports on a model as functions of plain values (docs/dev/FORMATS.md "Engine
// exports"): the layouts each export reads and writes, in one place for the worker and the tests.
// Uses nothing but the web platform. The exports on files and tables are in table.mjs.
import { EFFECTS, ERRORS, EVENT_FLAGS, FLAGS, LEVELS, NATIONAL_ONLY, NEXT_MOVE_FLAGS, PRIOR_KEYS, VARIABLES, check, cursor, f64s, flagWord, flagsOf } from "./codes.mjs";
import { whole, writeInput } from "./host.mjs";

// The `firstWeekday` of a baseline without weekday columns (MODEL.md "Defaults").
const NO_WEEKDAY = -1;
// The value of one unit of the KPI when the model does not say: a KPI in currency.
const CURRENCY_KPI_VALUE = 1;
// The transitions of a chain between two calls of its progress.
const CHAIN_STEP = 25;

export function defaultPriors(e, variable) {
  const values = f64s(e, e.mmm_default_priors(VARIABLES.indexOf(variable)));
  return Object.fromEntries(PRIOR_KEYS.map((key, i) => [key, values[i]]));
}

// The steps a screen offers for the carryover and the saturation of a media channel (MODEL.md
// "Priors as they are asked"), the first of each being the default.
export function priorSteps(e) {
  const d = defaultPriors(e, "media");
  const [qa, qb, la, lb, emu, esd, lmu, lsd] = f64s(e, e.mmm_prior_steps());
  return {
    carryover: {
      unknown: { alphaA: d.alphaA, alphaB: d.alphaB },
      quick: { alphaA: qa, alphaB: qb },
      lasting: { alphaA: la, alphaB: lb },
    },
    saturation: {
      default: { ecMu: d.ecMu, ecSd: d.ecSd },
      early: { ecMu: emu, ecSd: esd },
      late: { ecMu: lmu, ecSd: lsd },
    },
  };
}

// An ROI prior { roiMu, roiSd }, or null for what cannot make one: from the range that holds its
// middle 90%, from an experiment's estimate and standard error, and for the channels with spend of
// a count KPI without a value per unit, from the KPI total and their spend totals.
const roiPrior = (e, code) => {
  if (code === ERRORS.input) return null;
  const [roiMu, roiSd] = f64s(e, code);
  return { roiMu, roiSd };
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
export function roiPriorReading(e, { roiMu, roiSd }, value = 1) {
  const code = e.mmm_roi_prior_reading(roiMu, roiSd, value);
  if (code === ERRORS.input) return null;
  const [low, high, above] = f64s(e, code);
  return { low, high, above };
}

export function defaultConfig(e, nTimes, periodsPerYear) {
  const [nKnots, fourierOrder, period, maxLag, seasonSd, seasonPower, groupRho, firstWeekday] = f64s(
    e,
    e.mmm_default_config(nTimes, periodsPerYear),
  );
  return { nKnots, fourierOrder, period, maxLag, seasonSd, seasonPower, groupRho, firstWeekday };
}

// The config of `model`, of `T` periods, or its defaults with the weekday columns of a model of days.
export const configOf = (e, model, T) => model.config ?? { ...defaultConfig(e, T, model.periodsPerYear), firstWeekday: model.firstWeekday ?? NO_WEEKDAY };

// `series` with NaN, which the checks of the data read as no record, in the periods that are not
// `recorded` (null for all).
const onRecord = (series, recorded) => Array.from(series, (value, t) => (recorded && !recorded[t] ? NaN : value));

// The periods of the year in which the KPI rises every year: [{ first, length }] in bins
// (t mod floor(periodsPerYear)).
export function recurringPeaks(e, kpi, periodsPerYear, recorded = null) {
  writeInput(e, onRecord(kpi, recorded));
  const v = f64s(e, e.mmm_recurring_peaks(periodsPerYear));
  return Array.from({ length: v.length / 2 }, (_, i) => ({ first: v[2 * i], length: v[2 * i + 1] }));
}

// The correlation of each of `controls` with `kpi`, both as the model reads them, and whether the
// control is mostly the KPI again (MODEL.md "Reliability labels"): [{ correlation, kpiLike }].
// A correlation of a constant series is NaN.
export function controlCorrelations(e, kpi, controls, recorded = null) {
  if (controls.length === 0) return [];
  writeInput(e, [...onRecord(kpi, recorded), ...controls.flat()]);
  const out = f64s(e, e.mmm_control_correlations(kpi.length));
  return controls.map((_, k) => ({ correlation: out[2 * k], kpiLike: out[2 * k + 1] === 1 }));
}

// How much of `series` (one value a period) repeats with the calendar (`calendar_share`): NaN
// below two years or for a constant series.
export function calendarShare(e, series, periodsPerYear, recorded = null) {
  writeInput(e, onRecord(series, recorded));
  return f64s(e, e.mmm_calendar_share(periodsPerYear))[0];
}

// How each of `variables` shares the season of `kpi`, all of one length, and whether that raises
// `seasonal_overlap` (`season_overlaps`). A number that cannot be read is NaN.
export function seasonOverlaps(e, kpi, variables, periodsPerYear, recorded = null) {
  if (variables.length === 0) return [];
  writeInput(e, [...onRecord(kpi, recorded), ...variables.flat()]);
  const out = f64s(e, e.mmm_season_overlaps(kpi.length, periodsPerYear));
  return variables.map((_, i) => ({ calendarShare: out[3 * i], correlation: out[3 * i + 1], overlaps: out[3 * i + 2] === 1 }));
}

// A series (`GeoSeries`): `T` values of the country, or a row of them per geo, in the order of the
// KPI's geos (MODEL.md "Geography").
export const isPerGeo = (series) => typeof series[0] === "object" && series[0] !== null;

export const rowsOf = (series) => (isPerGeo(series) ? series : [series]);

// How the engine reads a control (`mmm_push_control`).
const AMOUNT = 0;
const PER_CAPITA = 1;
const MEAN = 2;

// Builds `model` (npm's `Model` or `GeoModel` with plain arrays; FORMATS.md "Engine exports",
// `mmm_build`), what it leaves out taking MODEL.md "Defaults"; a model of geos is one whose KPI is
// per geo. Forgets every model before it. Returns the number of parameters.
export function build(e, model) {
  e.mmm_reset();
  return buildBeside(e, model);
}

// Builds `model` as `build`, beside the mediators kept.
function buildBeside(e, model) {
  const perGeo = isPerGeo(model.kpi);
  const G = perGeo ? model.kpi.length : 1;
  const T = rowsOf(model.kpi)[0].length;
  const rows = (series) => checkedRows(series, G, T);
  writeInput(e, joined(rows(model.kpi)));
  check(e, e.mmm_set_kpi(G));
  if (model.recorded) {
    writeInput(e, flagsOfPeriods(model.recorded));
    check(e, e.mmm_set_recorded());
  }
  if (perGeo) {
    writeInput(e, model.population);
    check(e, e.mmm_set_population());
  }
  model.controls.forEach((series, k) => {
    writeInput(e, joined(rows(series)));
    check(e, e.mmm_push_control(isPerGeo(series) ? 0 : 1, perGeo ? controlKind(model, k) : AMOUNT));
  });
  const H = historyLength(model.channels);
  for (const c of model.channels) {
    const national = !isPerGeo(c.spend);
    if (!VARIABLES.includes(c.variable) || !EFFECTS.includes(c.effect)) throw new RangeError(`engine: no channel of variable ${c.variable} and effect ${c.effect}`);
    const zeros = new Float64Array(T);
    const frequency = c.frequency ?? (national ? zeros : c.spend.map(() => zeros));
    if ([c.media, frequency].some((s) => isPerGeo(s) === national)) throw new RangeError("engine: a channel's series are all national or all per geo");
    writeInput(e, [
      ...priorsOf(e, c),
      ...joined(rows(c.spend)),
      ...withHistory(rows(c.media), c.mediaHistory, H),
      ...withHistory(rows(frequency), c.frequencyHistory, H),
    ]);
    const flags = (c.flags ?? []).filter((flag) => !(perGeo && flag === NATIONAL_ONLY));
    check(e, e.mmm_push_channel(VARIABLES.indexOf(c.variable), EFFECTS.indexOf(c.effect), flagWord(flags), national ? 1 : 0, H));
  }
  return buildPushed(e, model, T);
}

// Whether each period has a record of the KPI, as the engine reads it.
const flagsOfPeriods = (recorded) => recorded.map((known) => (known ? 1 : 0));

// The kind of control `k` of a geo model.
function controlKind(model, k) {
  const [perCapita, mean] = [model.controlsPerCapita?.[k], model.controlsMean?.[k]];
  if (perCapita && mean) throw new RangeError(`engine: control ${k} is a mean: it cannot be per capita`);
  return perCapita ? PER_CAPITA : mean ? MEAN : AMOUNT;
}

// The most periods of media before the KPI any of the channels comes with.
const historyLength = (channels) =>
  Math.max(0, ...channels.flatMap((c) => [c.mediaHistory, c.frequencyHistory]).flatMap((h) => rowsOf(h ?? []).map((row) => row.length)));

// The values of `rows`, each after its row of `history` (a series, or none) and the zeros in
// front of it that make every channel's as long as `H` (FORMATS.md "Engine exports").
function withHistory(rows, history, H) {
  const past = history?.length > 0 ? rowsOf(history) : rows.map(() => []);
  if (past.length !== rows.length) {
    throw new RangeError(`engine: the media before the KPI has ${past.length} rows for a series of ${rows.length}`);
  }
  return rows.flatMap((row, g) => [...new Float64Array(H - past[g].length), ...past[g], ...row]);
}

// The rows of `series` in a model of `G` geos, each checked to have `T` values: the engine sees them
// end to end.
function checkedRows(series, G, T) {
  const rows = rowsOf(series);
  if (rows.length !== (isPerGeo(series) ? G : 1) || rows.some((row) => row.length !== T)) {
    throw new RangeError(`engine: a series does not have the ${T} periods of the KPI${isPerGeo(series) ? ` in each of ${G} geos` : ""}`);
  }
  return rows;
}

const joined = (rows) => rows.flatMap((row) => Array.from(row));

const priorsOf = (e, c) => {
  const priors = c.priors ?? defaultPriors(e, c.variable);
  return PRIOR_KEYS.map((key) => priors[key]);
};

// Sets the groups of the pushed channels and builds the model with its config.
function buildPushed(e, model, T) {
  const config = configOf(e, model, T);
  const grouped = model.channels.some((c) => c.group !== undefined);
  writeInput(e, grouped ? model.channels.map((c) => c.group ?? -1) : []);
  check(e, e.mmm_set_groups());
  return check(
    e,
    e.mmm_build(
      whole(config.nKnots, "nKnots"),
      whole(config.fourierOrder, "fourierOrder"),
      config.period,
      whole(config.maxLag, "maxLag"),
      config.seasonSd ?? NaN,
      config.seasonPower ?? NaN,
      config.groupRho ?? NaN,
      whole(config.firstWeekday ?? model.firstWeekday ?? NO_WEEKDAY, "firstWeekday"),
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

// The f64s of a summary: its mean and its 5%, 50% and 95% points.
const SUMMARY_LENGTH = 4;

// Pools the draws of every chain ([{ draws, divergent }]) of the model built last, for the
// summary and the plans that follow.
export function pool(e, chains) {
  for (const c of chains) {
    writeInput(e, c.draws);
    check(e, e.mmm_pool_chain(c.divergent));
  }
}

// Builds `model` and pools its `chains` for the exports after a run, with those of each of
// `mediators` (MODEL.md "Full funnel"): { model, chains, movedBy }, `movedBy` the channel of `model`
// that each of its channels is. The mediators are the last channels of `model`, in order.
export function poolRun(e, model, chains, mediators = []) {
  e.mmm_reset();
  for (const m of mediators) {
    buildBeside(e, m.model);
    pool(e, m.chains);
    writeInput(e, m.movedBy);
    check(e, e.mmm_keep_mediator());
  }
  buildBeside(e, model);
  pool(e, chains);
}

const labelOf = (r) => ({
  label: LEVELS[r.one()],
  flags: flagsOf(FLAGS, r.one()),
  contraction: r.one(),
  intervalRatio: r.one(),
  rhat: r.one(),
  essBulk: r.one(),
  activePeriods: r.one(),
  variation: r.one(),
  maxCorrelation: r.one(),
  maxCorrelationWith: r.one(),
  pointsPerEffect: r.one(),
});

// A part of a channel's effect with its label; null through a mediator it does not move.
function partOf(r) {
  const part = { contribution: r.summary(), roi: r.summary(), share: r.summary() };
  const [level, flags] = r.take(2);
  return level < 0 ? null : { ...part, label: LEVELS[level], flags: flagsOf(FLAGS, flags) };
}

// The parts of an effect as `read` takes each: the direct one, then through each of `J` mediators.
const partsOf = (J, read) => ({ direct: read(), mediators: Array.from({ length: J }, read) });

// Pools the draws of every chain and summarises them with the response curves at `multipliers`
// (MODEL.md "Results", "Reliability labels"); those of the country for a geo model. `C` channels of
// advertising and `J` mediators kept; without any the channels have no parts (null).
export function summarise(e, chains, multipliers, T, C, J = 0) {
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
    marginalRoi: r.summary(),
    responseCurve: r.summaries(M),
  }));
  const run = {
    dataLevel: LEVELS[r.one()],
    pointsPerEffect: r.one(),
    divergent: r.one(),
    draws: r.one(),
    flags: flagsOf(FLAGS, r.one()),
    kpiLikeControls: Array.from(r.take(r.one())),
  };
  const baselineShare = r.summary();
  run.mediaHistory = r.one();
  channels.forEach((channel) => (channel.reliability = labelOf(r)));
  channels.forEach((channel) => (channel.parts = J > 0 ? partsOf(J, () => partOf(r)) : null));
  const mediators = Array.from({ length: J }, () => ({ own: r.summaries(T), ownTotal: r.summary(), reliability: labelOf(r) }));
  if (!r.end()) throw new Error("engine: the summary is longer than its layout");
  return { multipliers: [...multipliers], baseline, contributions, baselineShare: baselineShare, channels, mediators, run };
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
  const channels = Array.from({ length: C }, () => ({ correlation: r.one(), partner: r.one(), tradesOff: r.one() === 1 }));
  if (!r.end()) throw new Error("engine: the layers are longer than their layout");
  return { groups: pooled, all, channels };
}

// The engine's limits (`mmm_limits`), named as npm's LIMITS.
export function limits(e) {
  const v = f64s(e, e.mmm_limits());
  const names = ["fileBytes", "rows", "columns", "fieldLength", "cells", "firstYear", "lastYear", "minPeriods", "maxSplitChannels", "minActivePeriods", "intervalMedium", "intervalLow", "maxDivergentShare", "minPointsPerEffect", "maxSplitValues", "kpiSeasonShare", "minEffectShare", "eventPaceDays", "eventChecks", "eventCheckBand", "eventChecksLow", "daysPerYear", "eventCheckWidth", "kpiLikeCorrelation", "eventUsualChange", "maxGeos", "channelSeasonShare", "seasonCorrelation", "minGapDays"];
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
// neither), `steps`, and `periods` for a set of them in place of the whole data.
export function reallocate(e, C, { budget = null, lower = null, upper = null, steps = null, periods = null } = {}) {
  if ((lower === null) !== (upper === null)) throw new RangeError("engine: lower and upper bounds go together");
  if (lower !== null && (lower.length !== C || upper.length !== C)) throw new RangeError(`engine: the bounds are not one per channel, ${C}`);
  if (budget !== null && !Number.isFinite(budget)) throw new RangeError(`engine: the budget is ${budget}, not a number`);
  writeInput(e, [...(periods ?? []), ...(lower ?? []), ...(upper ?? [])]);
  const r = cursor(f64s(e, e.mmm_reallocate(budget ?? NaN, whole(steps ?? defaultReallocation(e).steps, "steps"), periods?.length ?? -1)));
  const used = r.one();
  const before = r.take(C);
  const after = r.take(C);
  const taken = r.take(C);
  const boundary = r.take(C);
  const [contributionBefore, contributionAfter, roiAfter] = [r.summaries(C), r.summaries(C), r.summaries(C)];
  const found = {
    budget: used,
    periods: periods && [...periods],
    channels: Array.from({ length: C }, (_, i) => ({
      spendBefore: before[i],
      spendAfter: after[i],
      steps: taken[i],
      boundary: boundary[i],
      contributionBefore: contributionBefore[i],
      contributionAfter: contributionAfter[i],
      roiAfter: roiAfter[i],
    })),
    totalBefore: r.summary(),
    totalAfter: r.summary(),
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
  if (media.length !== C || (frequency !== null && frequency.length !== C)) throw new RangeError(NOT_A_PLAN);
  const zeros = new Array(horizon).fill(0);
  return [
    ...plannedControls(K, controls, horizon),
    ...media.flatMap((values) => plannedSeries(values, horizon)),
    ...(frequency ?? new Array(C).fill(null)).flatMap((values) => (values === null ? zeros : plannedSeries(values, horizon))),
  ];
}

const NOT_A_PLAN = "engine: a plan has one series per control and per channel";

function plannedSeries(values, H) {
  if (values.length !== H) throw new RangeError(`engine: a series of the plan is not ${H} periods long`);
  return Array.from(values);
}

// Per control 1 and its `H` planned values, or zeros for one at its mean.
function plannedControls(K, controls, H) {
  if (controls.length !== K) throw new RangeError(NOT_A_PLAN);
  return controls.flatMap((values) => (values === null ? new Array(1 + H).fill(0) : [1, ...plannedSeries(values, H)]));
}

// The media and the frequency of each channel over `H` periods, `rows[i]` series of each.
function plannedByGeo(rows, media, frequency, H) {
  if (media.length !== rows.length || (frequency !== null && frequency.length !== rows.length)) throw new RangeError(NOT_A_PLAN);
  return rows.flatMap((n, i) => {
    const values = (series) => {
      if (rowsOf(series).length !== n) throw new RangeError(`engine: the plan of channel ${i} is not ${n} series`);
      return rowsOf(series).flatMap((row) => plannedSeries(row, H));
    };
    const its = frequency?.[i] ?? null;
    return [...values(media[i]), ...(its === null ? new Array(n * H).fill(0) : values(its))];
  });
}

// The KPI over the periods of a plan (npm's `Plan`) after the data, from the pooled draws of a
// model of `K` controls, `C` channels and `J` mediators (MODEL.md "Forecast"). A geo model's plan is the
// country's; it cannot plan a control with a series per geo (null, its mean).
export function forecast(e, K, C, { horizon, controls, media, frequency = null, noiseSeed = null }, J = 0) {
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
    channelTotals: r.summaries(C),
    uplift: r.summary(),
    expectedTotal: r.summary(),
    predicted: r.summaries(H),
    predictedTotal: r.summary(),
    own: Array.from({ length: J }, () => r.summaries(H)),
    ownTotals: r.summaries(J),
  };
  if (!r.end()) throw new Error("engine: the forecast is longer than its layout");
  // Without a seed the engine writes NaN in their place.
  if (noiseSeed === null) {
    found.predicted = null;
    found.predictedTotal = null;
  }
  return found;
}

// How much the interval of each channel's effect would narrow if the periods of a plan (as
// `forecast` takes it, with the `seed` of the KPIs simulated) were observed (MODEL.md "Next move").
// With `J` mediators also that of the direct parts. A geo model has `rows`, the number of series of
// each channel, and its plan a `GeoSeries` of that many per channel ("Next move of a geo model").
export function nextMove(e, K, C, { horizon, controls, media, frequency = null, seed }, J = 0, rows = null) {
  if (rows === null) writePlan(e, K, C, { horizon, controls, media, frequency });
  else writeInput(e, [...plannedControls(K, controls, horizon), ...plannedByGeo(rows, media, frequency, horizon)]);
  const [high, low] = seedHalves(seed);
  const r = cursor(f64s(e, e.mmm_next_move(horizon, high, low)));
  const ratio = Array.from(r.take(C));
  const [effectiveDraws, draws, bits, cap] = r.take(4);
  const directRatio = J > 0 ? Array.from(r.take(C)) : null;
  if (!r.end()) throw new Error("engine: the next move is longer than its layout");
  return {
    ratio,
    directRatio,
    effectiveDraws,
    draws,
    flags: flagsOf(NEXT_MOVE_FLAGS, bits),
    cap: LEVELS[cap],
  };
}

// The `segments` ({ first, days }) of an event read from the pooled draws of the model of the days
// before it (MODEL.md "Evaluation of an event"): the plan of its days as `forecast` takes it, with
// the `actual` KPI of those days and the `seed` of the predicted KPI.
export function eventEffect(e, K, C, { horizon, controls, media, frequency = null, actual, segments, seed }) {
  if (actual.length !== horizon) throw new RangeError(`engine: the actual KPI is not ${horizon} periods long`);
  writeInput(e, [...planValues(K, C, { horizon, controls, media, frequency }), ...Array.from(actual), ...segments.flatMap((s) => [s.first, s.days])]);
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
// first, clear of the `declared` periods ({ first, days }) (MODEL.md "Evaluation of an event").
export function checkWindows(e, start, length, declared, periodsPerYear) {
  writeInput(e, declared.flatMap((d) => [d.first, d.days]));
  return Array.from(f64s(e, e.mmm_check_windows(start, length, periodsPerYear)));
}

// The label of an event evaluated on `nTimes` days, from the multiplier (its q05 and q95) of
// each of its check windows: { label, flags, off }. `kpiLike`: a control of the event's model is mostly
// the KPI again over the days fitted (controlCorrelations).
export function eventLabel(e, nTimes, periodsPerYear, checks, kpiLike = false) {
  writeInput(e, checks.flatMap((c) => [c.q05, c.q95]));
  const [label, bits, off] = f64s(e, e.mmm_event_label(nTimes, periodsPerYear, kpiLike ? 1 : 0));
  return { label: LEVELS[label], flags: flagsOf(EVENT_FLAGS, bits), off };
}

// What the pooled draws of a model of `C` channels and `J` mediators say about `spans` ({ first,
// periods }) of its data (MODEL.md "Results over a span").
export function spans(e, C, spans, J = 0) {
  writeInput(e, spans.flatMap((s) => [s.first, s.periods]));
  const r = cursor(f64s(e, e.mmm_spans()));
  const found = spans.map(() => {
    const [first, periods, kpi] = r.take(3);
    const spend = Array.from(r.take(C));
    const baseline = r.summary();
    const did = () => ({ contribution: r.summary(), activity: r.summary(), roi: r.summary(), share: r.summary() });
    const channels = Array.from({ length: C }, did);
    const own = r.summaries(J);
    channels.forEach((channel) => (channel.parts = J > 0 ? partsOf(J, did) : null));
    return { first, periods, kpi, spend, baseline, own, channels };
  });
  if (!r.end()) throw new Error("engine: the spans are longer than their layout");
  return found;
}

// What the pooled draws of a model of `G` geos, `C` channels and `J` mediators say about each geo over
// `span` ({ first, periods }) (MODEL.md "Results per geo"); `cap` is the most a channel's label is there.
export function geoResults(e, G, C, span, J = 0) {
  const r = cursor(f64s(e, e.mmm_geo_results(span.first, span.periods)));
  const channel = () => ({ spend: r.one(), contribution: r.summary(), activity: r.summary(), roi: r.summary(), above: r.one(), cap: LEVELS[r.one()] });
  const found = Array.from({ length: G }, () => {
    const kpi = r.one();
    const baseline = r.summary();
    const channels = Array.from({ length: C }, channel);
    return { kpi, baseline, channels, own: r.summaries(J) };
  });
  if (!r.end()) throw new Error("engine: the results per geo are longer than their layout");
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

// What the channels bring together over each of the `sets` of periods at `multipliers` (MODEL.md
// "Response curves over periods", "Totals").
export function periodTotals(e, sets, multipliers) {
  writeInput(e, [...sets.flatMap((set) => [set.length, ...set]), ...multipliers]);
  const r = cursor(f64s(e, e.mmm_period_totals(sets.length)));
  const found = sets.map(() => {
    const channels = Array.from(r.take(r.take(1)[0]));
    const [spend, boundary] = r.take(2);
    const points = multipliers.map(() => ({ total: r.summary(), roas: r.summary(), marginal: r.summary() }));
    const of = (key) => points.map((p) => p[key]);
    return { channels, spend, boundary, total: of("total"), roas: of("roas"), marginal: of("marginal") };
  });
  if (!r.end()) throw new Error("engine: the totals do not fit their layout");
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
  const [r2, mape, mapeExcluded, wmape] = values;
  return { r2, mape, mapeExcluded, wmape };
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
// of those periods with the controls and channels of the model built, without its mediators, and
// `mediators`, such a model for each of theirs (MODEL.md "Model comparison").
export function heldOut(e, actual, mediators = []) {
  writeInput(e, [actual, ...mediators].flatMap(happened));
  return f64s(e, e.mmm_held_out(rowsOf(actual.kpi)[0].length));
}

// What happened to the controls and channels of `actual`, a model, as `mmm_held_out` reads it.
function happened(actual) {
  const perGeo = isPerGeo(actual.kpi);
  const G = perGeo ? actual.kpi.length : 1;
  const H = perGeo ? actual.kpi[0].length : actual.kpi.length;
  const values = (series) => joined(checkedRows(series, G, H));
  return [
    ...actual.controls.flatMap(values),
    ...actual.channels.flatMap((c) => [...values(c.media), ...(c.frequency ? values(c.frequency) : rowsOf(c.media).flatMap(() => new Array(H).fill(0)))]),
  ];
}

// The number of last periods held out to compare models, from whether each has a record of the KPI.
export function holdoutLength(e, recorded) {
  writeInput(e, flagsOfPeriods(recorded));
  return check(e, e.mmm_holdout_length());
}
