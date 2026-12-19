// A control that is the KPI again: what entering it does to the labels of weekly trials and of
// evaluated events, and which measure could tell it apart before a run.
//   node bench/decisions/kpi_like.mjs [--seeds N] [--event-seeds M] [--limit L]
import { isMainThread } from "node:worker_threads";
import { option } from "../lib/args.mjs";
import { writeResult } from "../lib/results.mjs";
import { nearestRank } from "../lib/stats.mjs";
import { DEFINITIONS, SEED, answerJobs, fullRun, judged, modelOf, rates, runAll, trialData } from "../lib/trials.mjs";
import { PERIODS_PER_YEAR, WINDOW_SAMPLER, evaluated, rates as eventRates } from "../lib/event.mjs";
import * as glue from "../../engine_worker/js/engine.mjs";
import { DEFAULT_SAMPLER } from "../../npm/src/settings.ts";

const MEASURES = ["level", "log", "change", "rest"];
const THRESHOLDS = [0.9, 0.95, 0.97, 0.98, 0.99];
const EVENT_KINDS = ["base", "no_season"];
const EVENT_CORRELATIONS = [0.999, 0.99, 0.95, 0.8];

// One trial under one control: per channel its label and what it got right, or the event's
// multiplier, its check windows and its label.
function run(e, job) {
  const { type, trial, control } = job;
  const head = { type, name: trial.name, kind: trial.kind, control: control.name, measures: control.measures };
  if (type === "weekly") {
    const model = modelOf(e, trial);
    const results = fullRun(e, control.series === null ? model : { ...model, controls: [control.series] });
    return {
      ...head,
      effect: trial.effect,
      data_level: results.run.data_level,
      channels: results.channels.map((c, i) => ({
        label: c.reliability.label,
        flags: c.reliability.flags,
        roi: { q05: c.roi.q05, q50: c.roi.q50, q95: c.roi.q95 },
        ...judged(trial.true.roi[i], c.roi),
      })),
    };
  }
  const r = evaluated(e, trial, control.series === null ? [] : [control.series]);
  const label = glue.eventLabel(e, r.days_fitted, PERIODS_PER_YEAR, r.checks.map((c) => [c.engine.q05, c.engine.q95]));
  return { ...head, lift: trial.lift, days_fitted: r.days_fitted, event: r.event, checks: r.checks, label: label.label, flags: label.flags };
}

const LEVELS = ["high", "medium", "low"];
const capped = (label, cap) => (LEVELS.indexOf(label) < LEVELS.indexOf(cap) ? cap : label);

if (!isMainThread) answerJobs(run);
else {
  const seeds = option("--seeds", 3);
  const eventSeeds = option("--event-seeds", 2);
  const eventOptions = ["--event-seeds", eventSeeds, "--event-kinds", ...EVENT_KINDS, "--event-correlations", ...EVENT_CORRELATIONS];
  const { weekly, events } = trialData("kpi-like", "--seeds", seeds, ...eventOptions);
  const strip = (t) => ({ ...t, controls: undefined });
  const limit = option("--limit", null);
  const all = [
    // The event trials first: each takes the longest.
    ...events.flatMap((t) => t.controls.map((control) => ({ type: "event", trial: strip(t), control }))),
    ...weekly.flatMap((t) => t.controls.map((control) => ({ type: "weekly", trial: strip(t), control }))),
  ];
  // --limit N: the first N runs of each type only, to try the script.
  const jobs = limit === null ? all : [...all.filter((j) => j.type === "event").slice(0, limit), ...all.filter((j) => j.type === "weekly").slice(0, limit)];
  const done = await runAll(new URL(import.meta.url), jobs, (progress, r) =>
    console.log(`${progress} ${r.type} ${r.name} ${r.control}: ${r.type === "weekly" ? r.channels.map((c) => `${c.label}${c.wrong ? "×" : ""}`).join(" ") : `${r.label} ${r.event.engine.q50.toFixed(2)} (truth ${r.event.engine.truth.toFixed(2)})${r.event.engine.covered ? "" : "×"}`}`),
  );

  const names = [...new Set(done.map((r) => r.control))];
  const caught = (r, measure, threshold) => r.measures !== null && r.measures[measure] >= threshold;
  const summary = (list) => {
    const out = {};
    for (const m of MEASURES) {
      const v = list.filter((r) => r.measures !== null).map((r) => r.measures[m]).sort((a, b) => a - b);
      out[m] = v.length === 0 ? null : { min: v[0], median: nearestRank(v, 0.5), max: v[v.length - 1] };
    }
    return out;
  };
  const weeklyRows = (list, cap = null) => list.flatMap((r) => r.channels.map((c) => ({ ...c, label: cap === null ? c.label : capped(c.label, cap) })));
  const eventRows = (list, cap = null) => list.map((r) => ({ kind: r.kind, lift: r.lift, label: cap === null ? r.label : capped(r.label, cap), engine: r.event.engine }));

  const byControl = (type) =>
    Object.fromEntries(
      names
        .map((n) => [n, done.filter((r) => r.type === type && r.control === n)])
        .filter(([, list]) => list.length > 0)
        .map(([n, list]) => [
          n,
          {
            runs: list.length,
            measures: summary(list),
            ...(type === "weekly"
              ? { all: rates(weeklyRows(list)), by_effect: Object.fromEntries(["large", "small"].map((f) => [f, rates(weeklyRows(list.filter((r) => r.effect === f)))])) }
              : { all: eventRates(eventRows(list)) }),
          },
        ]),
    );

  // A candidate rule: a control whose measure is at or above the threshold caps the labels of its
  // run. Per rule, how many runs of each control it catches, and the rates over every run with a
  // control when the cap is medium or low.
  const withControl = done.filter((r) => r.control !== "none");
  const candidates = [];
  for (const m of MEASURES) {
    for (const threshold of THRESHOLDS) {
      const catches = Object.fromEntries(names.filter((n) => n !== "none").map((n) => [n, done.filter((r) => r.control === n && caught(r, m, threshold)).length]));
      const under = (cap) => {
        const keep = (r) => (caught(r, m, threshold) ? cap : null);
        const w = withControl.filter((r) => r.type === "weekly");
        const ev = withControl.filter((r) => r.type === "event");
        return {
          weekly: rates(w.flatMap((r) => weeklyRows([r], keep(r)))),
          events: eventRates(ev.flatMap((r) => eventRows([r], keep(r)))),
        };
      };
      candidates.push({ measure: m, threshold, catches, medium: under("medium"), low: under("low") });
    }
  }
  const out = {
    samplers: { weekly: { ...DEFAULT_SAMPLER, seed: SEED }, event: { ...DEFAULT_SAMPLER, seed: SEED }, checks: { ...WINDOW_SAMPLER, seed: SEED } },
    trials: { weekly: weekly.length, weekly_seeds: seeds, events: events.length, event_kinds: EVENT_KINDS, event_seeds: eventSeeds },
    controls: {
      none: "no control",
      r: "the KPI plus a normal noise, correlation with the KPI about the number (synthetic.kpi_like_control)",
      peaks: "the true periods of the KPI's peaks (synthetic.trial_peaks), for the weekly types whose KPI has them",
    },
    measures: {
      level: "correlation of the control and the KPI",
      log: "correlation of their logs (of 1 plus each)",
      change: "correlation of their changes from one period to the next",
      rest: "correlation of what remains of each after the default baseline (knots, Fourier terms, weekday columns for days)",
    },
    definitions: { ...DEFINITIONS, event_rates: "as bench/decisions/event_labels.mjs" },
    weekly: byControl("weekly"),
    events: byControl("event"),
    candidates,
    runs: done,
  };
  for (const [n, r] of Object.entries(out.weekly)) console.log(`weekly ${n.padEnd(7)} high ${r.all.labels.high} wrong among high ${r.all.wrong_among_high} among high or medium ${r.all.wrong_among_high_or_medium} | level ${r.measures.level?.median?.toFixed(3) ?? "-"}`);
  for (const [n, r] of Object.entries(out.events)) console.log(`event  ${n.padEnd(7)} ${JSON.stringify(r.all)}`);
  writeResult("kpi_like", out);
}
