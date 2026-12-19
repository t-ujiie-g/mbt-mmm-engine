// The evaluation of an event by a simple baseline and by the engine's, on every event trial and on
// windows of its history.
//   node bench/decisions/event.mjs [--trials N] [--baseline B]
import { isMainThread } from "node:worker_threads";
import { option } from "../lib/args.mjs";
import { writeResult } from "../lib/results.mjs";
import { median, round3, share } from "../lib/stats.mjs";
import { SEED, answerJobs, runAll } from "../lib/trials.mjs";
import { BASELINES, WINDOW_SAMPLER, engine, judged, readEventTrials, simple, weekdayOf } from "../lib/event.mjs";
import { DEFAULT_SAMPLER } from "../../npm/src/settings.ts";

function runTrial(e, { trial, baseline }) {
  const weekday = trial.dates.map(weekdayOf);
  const evaluate = (w, sampler) => ({
    start: w.start,
    simple: judged(w.truth, simple(trial, weekday, w.start, w.length)),
    engine: judged(w.truth, engine(e, trial, weekday, w.start, w.length, sampler, baseline)),
  });
  return {
    name: trial.name,
    kind: trial.kind,
    lift: trial.lift,
    days: trial.kpi.length,
    event: evaluate(trial.event, DEFAULT_SAMPLER),
    windows: trial.windows.map((w) => evaluate(w, WINDOW_SAMPLER)),
  };
}

// The rates of a group of evaluations of one baseline.
function rates(rows) {
  const kept = rows.filter((r) => r !== null);
  const of = (keep) => share(kept.filter(keep).length, kept.length);
  const mid = (xs) => (xs.length === 0 ? null : round3(median(xs)));
  return {
    evaluated: kept.length,
    covered: of((r) => r.covered),
    claims: of((r) => r.claims),
    log_error_median: mid(kept.map((r) => r.log_error)),
    width_median: mid(kept.map((r) => r.width)),
  };
}

if (!isMainThread) answerJobs(runTrial);
else {
  const trials = readEventTrials(option("--trials", null));
  const fmt = (r) => (r === null ? "—" : `${r.q50.toFixed(2)} (${r.q05.toFixed(2)}–${r.q95.toFixed(2)})${r.covered ? "" : "×"}`);
  const baseline = option("--baseline", null, String);
  if (baseline !== null && !(baseline in BASELINES)) throw new RangeError(`--baseline: one of ${Object.keys(BASELINES).join(", ")}`);
  const report = (progress, r) => console.log(`${progress} ${r.name}: truth ${r.event.engine.truth.toFixed(2)} simple ${fmt(r.event.simple)} engine ${fmt(r.event.engine)}`);
  const done = await runAll(new URL(import.meta.url), trials.map((trial) => ({ trial, baseline })), report);

  const kinds = [...new Set(done.map((t) => t.kind))];
  const lifts = [...new Set(done.map((t) => t.lift))];
  const methods = ["simple", "engine"];
  const of = (rows, m) => rates(rows.map((r) => r[m]));
  const both = (rows) => Object.fromEntries(methods.map((m) => [m, of(rows, m)]));
  const events = (keep) => done.filter(keep).map((t) => t.event);
  const windows = (keep) => done.filter(keep).flatMap((t) => t.windows);
  const out = {
    baseline: baseline ?? "default",
    samplers: { event: { ...DEFAULT_SAMPLER, seed: SEED }, windows: { ...WINDOW_SAMPLER, seed: SEED } },
    definitions: {
      multiplier: "the KPI of the window over its baseline; the truth is the expected KPI over what it would have been without the undeclared events in it and with the advertising at its pace",
      covered: "the true multiplier is inside the 90% interval",
      claims: "the 5% point of the multiplier is above 1: the evaluation says there was an uplift",
      log_error_median: "median of |log(median / truth)|",
      width_median: "median of q95 / q05",
    },
    trials: done.length,
    event: Object.fromEntries(lifts.map((f) => [f, { all: both(events((t) => t.lift === f)), by_type: Object.fromEntries(kinds.map((k) => [k, both(events((t) => t.lift === f && t.kind === k))])) }])),
    windows: { all: both(windows(() => true)), by_type: Object.fromEntries(kinds.map((k) => [k, both(windows((t) => t.kind === k))])) },
    runs: done,
  };
  for (const f of lifts) for (const m of methods) console.log("event", f, m, JSON.stringify(out.event[f].all[m]));
  for (const m of methods) console.log("windows", m, JSON.stringify(out.windows.all[m]));
  writeResult(baseline === null ? "event" : `event_${baseline}`, out);
}
