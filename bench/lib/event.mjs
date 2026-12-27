// What the measurements on the event trials (trials.event_trials) share: the trials, the simple
// baseline and the engine's baseline of a window, a trial evaluated with its check windows, what
// an evaluation got right and the rates of a rule.
import { flag, option } from "./args.mjs";
import { readResult } from "./results.mjs";
import { SEED, runAll, sample, trialData } from "./trials.mjs";
import { quantile, share, sum } from "./stats.mjs";
import * as glue from "../../engine_worker/js/engine.mjs";
import { DEFAULT_SAMPLER, EVENT_CHECK_SAMPLER } from "../../npm/src/settings.ts";

export const PERIODS_PER_YEAR = 365.25;
// A year of days: below it the default baseline has no seasonality (MODEL.md "Defaults").
export const YEAR = 365;
// An event whose true multiplier is below this has no uplift to find.
export const NO_UPLIFT = 1.02;
export const WINDOW_SAMPLER = EVENT_CHECK_SAMPLER;

// Baselines of a model of `T` days to compare with the default (MODEL.md "Defaults"), as the
// settings they change: knots every quarter or every month instead of every year, a carryover of
// four weeks instead of eight days, a seasonality of order 16 instead of 8.
export const BASELINES = {
  knots_quarter: (T) => ({ nKnots: Math.min(T, Math.floor(T / 91) + 1) }),
  knots_month: (T) => ({ nKnots: Math.min(T, Math.floor(T / 30) + 1) }),
  lag_28: (T) => ({ maxLag: Math.min(T, 28) }),
  order_16: (T) => (T >= YEAR ? { fourierOrder: 16 } : {}),
};

// Every trial of trials.event_trials (of trials.event_noisy_trials with `noisy`), the first
// `count` only when given. Each carries `pace_days`, the days its pace is read over.
export const readEventTrials = (count = null, noisy = false) =>
  trialData("events", ...(noisy ? ["--noisy"] : []), ...(count === null ? [] : ["--count", count]));

// Day of the week of an ISO date, Monday 0.
export const weekdayOf = (iso) => (new Date(`${iso}T00:00:00Z`).getUTCDay() + 6) % 7;
const overlaps = (a, n, e) => e.start < a + n && a < e.start + e.length;

// The simple baseline of the window of `n` days from `a`: per weekday the mean log KPI of the
// pace days before it. Returns actual over baseline.
function simpleRatio(trial, weekday, a, n) {
  const logs = Array.from({ length: 7 }, () => []);
  for (let t = a - trial.pace_days; t < a; t++) logs[weekday[t]].push(Math.log(trial.kpi[t]));
  const level = logs.map((l) => Math.exp(sum(l) / l.length));
  let actual = 0;
  let base = 0;
  for (let t = a; t < a + n; t++) {
    actual += trial.kpi[t];
    base += level[weekday[t]];
  }
  return actual / base;
}

// The simple baseline's multiplier, its interval from the same calculation on every earlier
// window clear of the declared events; null with fewer than 10 of them.
export function simple(trial, weekday, a, n) {
  const point = simpleRatio(trial, weekday, a, n);
  const errors = [];
  for (let b = trial.pace_days; b + n <= a; b++) {
    if (!trial.declared.some((e) => overlaps(b, n, e))) errors.push(simpleRatio(trial, weekday, b, n));
  }
  if (errors.length < 10) return null;
  errors.sort((x, y) => x - y);
  return { q05: point / quantile(errors, 0.95), q50: point / quantile(errors, 0.5), q95: point / quantile(errors, 0.05), calibration: errors.length };
}

// The engine's multiplier of the window of `n` days from `a`, fitted on the days before it, the
// default baseline changed by `baseline` (a key of BASELINES, or null). `extra` are more controls
// over every day; `steady` gives the multiplier with each held at its mean over the pace days.
export function engine(e, trial, weekday, a, n, sampler, baseline, own = null, extra = []) {
  const dummy = (days, keep) => Array.from({ length: days.length }, (_, i) => (keep(days[i]) ? 1 : 0));
  const fitDays = Array.from({ length: a }, (_, t) => t);
  const windowDays = Array.from({ length: n }, (_, i) => a + i);
  const weekdays = Array.from({ length: 6 }, (_, k) => (days) => dummy(days, (t) => weekday[t] === k));
  const inWindow = (t) => t >= a && t < a + n;
  // A declared event is a control when it falls in the days fitted. `own` declares the window's own
  // days: not at all (null), as a period of their own ("single"), or as the history's declared
  // events, whose controls are then 1 on it too ("recurring").
  const declared = trial.declared
    .filter((ev) => ev.start < a)
    .map((ev) => (days) => dummy(days, (t) => (t >= ev.start && t < ev.start + ev.length) || (own === "recurring" && inWindow(t))));
  const controls = [...weekdays, ...declared, ...(own === "single" ? [(days) => dummy(days, inWindow)] : []), ...extra.map((x) => (days) => days.map((t) => x[t]))];
  const spend = trial.spend.slice(0, a);
  const model = {
    kpi: trial.kpi.slice(0, a),
    controls: controls.map((c) => c(fitDays)),
    channels: [{ variable: "media", effect: "roi", spend, media: spend, frequency: null }],
    periodsPerYear: PERIODS_PER_YEAR,
    config: { ...glue.defaultConfig(e, a, PERIODS_PER_YEAR), ...(baseline === null ? {} : BASELINES[baseline](a)) },
  };
  const { chains } = sample(e, model, sampler);
  glue.build(e, model);
  glue.pool(e, chains);
  const days = trial.pace_days;
  const pace = sum(trial.spend.slice(a - days, a)) / days;
  const actual = sum(trial.kpi.slice(a, a + n));
  const planned = controls.map((c) => c(windowDays));
  const read = (plan) => multiplier(actual, glue.forecast(e, plan.length, 1, { horizon: n, controls: plan, media: [new Array(n).fill(pace)], noiseSeed: SEED }).predictedTotal);
  const steady = extra.map((x, k) => {
    const usual = sum(x.slice(a - days, a)) / days;
    return read(planned.map((series, j) => (j === controls.length - extra.length + k ? new Array(n).fill(usual) : series)));
  });
  return { ...read(planned), ...(extra.length > 0 ? { steady } : {}), divergent: sum(chains.map((c) => c.divergent)), config: model.config };
}

// The multiplier of `actual` from the quantiles of its baseline (MODEL.md "Evaluation of an
// event", event_multiplier): without an upper end when the baseline's 5% point is not above 0, not
// a number when its median is not either.
function multiplier(actual, p) {
  if (p.q05 > 0) return { q05: actual / p.q95, q50: actual / p.q50, q95: actual / p.q05 };
  if (p.q50 > 0 && actual > 0) return { q05: actual / p.q95, q50: actual / p.q50, q95: Infinity };
  return { q05: NaN, q50: NaN, q95: NaN };
}

export const judged = (truth, r) => (r === null ? null : { ...r, truth, covered: truth >= r.q05 && truth <= r.q95, claims: r.q05 > 1, log_error: Math.abs(Math.log(r.q50 / truth)), width: r.q95 / r.q05 });

// A trial evaluated as an application would: its event under the default sampler, its check
// windows (post_reference.check_windows) under WINDOW_SAMPLER, with the controls `extra` besides.
export function evaluated(e, trial, extra = []) {
  const weekday = trial.dates.map(weekdayOf);
  const evaluate = (w, sampler) => ({ start: w.start, engine: judged(w.truth, engine(e, trial, weekday, w.start, w.length, sampler, null, null, extra)) });
  return {
    name: trial.name,
    kind: trial.kind,
    lift: trial.lift,
    days_fitted: trial.event.start,
    event: evaluate(trial.event, DEFAULT_SAMPLER),
    checks: trial.checks.map((w) => evaluate(w, WINDOW_SAMPLER)),
  };
}

// The samplers of evaluated(), as a result records them.
export const EVALUATION_SAMPLERS = { event: { ...DEFAULT_SAMPLER, seed: SEED }, checks: { ...WINDOW_SAMPLER, seed: SEED } };

// The evaluated trials of the measurement `name`, run by `script` (the caller), or with --relabel
// those its result holds; `head` is then the date and commit of that result, for writeResult.
export async function evaluatedTrials(name, script, noisy = false) {
  if (flag("--relabel")) {
    const { measured, engine_commit, runs } = readResult(name);
    return { head: { measured, engine_commit }, runs };
  }
  const interval = (r) => `${r.q50.toFixed(2)} (${r.q05.toFixed(2)}–${r.q95.toFixed(2)})${r.covered ? "" : "×"}`;
  const runs = await runAll(script, readEventTrials(option("--trials", null), noisy), (progress, r) => {
    console.log(`${progress} ${r.name}: truth ${r.event.engine.truth.toFixed(2)} ${interval(r.event.engine)} | checks ${r.checks.map((c) => interval(c.engine)).join(" ")}`);
  });
  return { head: {}, runs };
}

// The rates of a group of events under one rule: the labels, and how often the interval missed
// the truth or said there was an uplift where there was none (the true multiplier below NO_UPLIFT).
export function rates(rows) {
  const count = (keep) => rows.filter(keep).length;
  const high = count((r) => r.label === "high");
  const highOrMedium = count((r) => r.label !== "low");
  const none = (r) => r.engine.truth < NO_UPLIFT;
  return {
    events: rows.length,
    labels: { high, medium: highOrMedium - high, low: rows.length - highOrMedium },
    missed_among_high: share(count((r) => r.label === "high" && !r.engine.covered), high),
    missed_among_high_or_medium: share(count((r) => r.label !== "low" && !r.engine.covered), highOrMedium),
    false_uplift_not_low: count((r) => r.label !== "low" && none(r) && r.engine.claims),
    false_uplift_all: count((r) => none(r) && r.engine.claims),
    no_uplift_events: count(none),
    covered_not_high: share(count((r) => r.engine.covered && r.label !== "high"), count((r) => r.engine.covered)),
  };
}

// The rates of `runs` under each rule of `rules` (a label from an evaluated trial): over all of
// them, by lift and by type.
export function ratesByRule(rules, runs) {
  const kinds = [...new Set(runs.map((t) => t.kind))];
  const lifts = [...new Set(runs.map((t) => t.lift))];
  return Object.fromEntries(
    Object.entries(rules).map(([name, rule]) => {
      const rows = runs.map((t) => ({ kind: t.kind, lift: t.lift, label: rule(t), engine: t.event.engine }));
      return [
        name,
        {
          all: rates(rows),
          by_lift: Object.fromEntries(lifts.map((f) => [f, rates(rows.filter((r) => r.lift === f))])),
          by_type: Object.fromEntries(kinds.map((k) => [k, rates(rows.filter((r) => r.kind === k))])),
        },
      ];
    }),
  );
}
