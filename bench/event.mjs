// The evaluation of an event as it can be done today (Phase 12, step 1): every trial of
// synthetic.event_trials (daily data with one event of known uplift) evaluated by two baselines,
// on the event and on windows of the history outside any event.
//
// - simple: the level and weekday shape of the EVENT_PACE_DAYS days before the window (the mean
//   log KPI of each weekday); its interval from how far the same calculation falls on every
//   earlier window clear of the declared events.
// - engine: the engine's model fitted on the days before the window (periods per year 365.25,
//   the default baseline, the weekdays and the declared events as controls, the advertising as
//   one channel), and the predicted KPI of the window (`forecast` with its noise) with the
//   advertising at its pace before the window. The default sampler for the event, a short one for
//   the windows of the history.
//
// Each gives the multiplier, actual over baseline, with its 90% interval, set against the truth.
// It records no time: trials run in parallel threads. Writes bench/results/event.json, or with
// --baseline B bench/results/event_B.json: the engine's baseline of BASELINES[B] in place of the
// default for the days fitted (Phase 12, step 2b: the defaults of a model of days).
//
//   node bench/event.mjs [--trials N] [--baseline B]   (from the repository root; builds npm/ first; N: the first N trials only)
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { execFileSync } from "node:child_process";
import { isMainThread, parentPort, workerData } from "node:worker_threads";
import { root } from "./lib/harness.mjs";
import { SEED, engineCommit, runAll } from "./lib/trials.mjs";
import { BASELINES, WINDOW_SAMPLER, engine, judged, quantile, readEventTrials, simple, weekdayOf } from "./lib/event.mjs";
import { instantiate } from "../engine_worker/js/host.mjs";
import { DEFAULT_SAMPLER } from "../npm/src/settings.ts";

function runTrial(e, trial, baseline) {
  const weekday = trial.dates.map(weekdayOf);
  const evaluate = (w, sampler) => ({
    start: w.start,
    simple: judged(w.truth, simple(trial, weekday, w.start, w.length)),
    engine: judged(w.truth, engine(e, trial, weekday, w.start, w.length, sampler, baseline)),
  });
  const full = { chains: DEFAULT_SAMPLER.chains, warmup: DEFAULT_SAMPLER.warmup, draws: DEFAULT_SAMPLER.draws };
  return {
    name: trial.name,
    kind: trial.kind,
    lift: trial.lift,
    days: trial.kpi.length,
    event: evaluate(trial.event, full),
    windows: trial.windows.map((w) => evaluate(w, WINDOW_SAMPLER)),
  };
}

// The rates of a group of evaluations of one baseline.
function rates(rows) {
  const kept = rows.filter((r) => r !== null);
  const share = (k) => (kept.length === 0 ? null : Math.round((1000 * kept.filter(k).length) / kept.length) / 1000);
  const median = (xs) => (xs.length === 0 ? null : Math.round(1000 * quantile([...xs].sort((a, b) => a - b), 0.5)) / 1000);
  return {
    evaluated: kept.length,
    covered: share((r) => r.covered),
    claims: share((r) => r.claims),
    log_error_median: median(kept.map((r) => r.log_error)),
    width_median: median(kept.map((r) => r.width)),
  };
}

if (!isMainThread) {
  const e = await instantiate(readFileSync(workerData.wasm));
  parentPort.on("message", (trial) => parentPort.postMessage(runTrial(e, trial, workerData.baseline)));
} else {
  const at = process.argv.indexOf("--trials");
  const trials = readEventTrials(at < 0 ? null : Number(process.argv[at + 1]));
  execFileSync("npm", ["run", "build"], { cwd: join(root, "npm"), stdio: "inherit" });
  const wasm = join(root, "npm/dist/engine.wasm");
  const fmt = (r) => (r === null ? "—" : `${r.q50.toFixed(2)} (${r.q05.toFixed(2)}–${r.q95.toFixed(2)})${r.covered ? "" : "×"}`);
  const b = process.argv.indexOf("--baseline");
  const baseline = b < 0 ? null : process.argv[b + 1];
  if (baseline !== null && !(baseline in BASELINES)) throw new RangeError(`--baseline: one of ${Object.keys(BASELINES).join(", ")}`);
  const done = await runAll(new URL(import.meta.url), trials, { wasm, baseline }, (progress, r) => {
    console.log(`${progress} ${r.name}: truth ${r.event.engine.truth.toFixed(2)} simple ${fmt(r.event.simple)} engine ${fmt(r.event.engine)}`);
  });

  const kinds = [...new Set(done.map((t) => t.kind))];
  const lifts = [...new Set(done.map((t) => t.lift))];
  const methods = ["simple", "engine"];
  const of = (rows, m) => rates(rows.map((r) => r[m]));
  const both = (rows) => Object.fromEntries(methods.map((m) => [m, of(rows, m)]));
  const events = (keep) => done.filter(keep).map((t) => t.event);
  const windows = (keep) => done.filter(keep).flatMap((t) => t.windows);
  const out = {
    measured: new Date().toISOString().slice(0, 10),
    engine_commit: engineCommit(),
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
  const name = baseline === null ? "event.json" : `event_${baseline}.json`;
  writeFileSync(join(root, "bench/results", name), JSON.stringify(out, null, 1) + "\n");
  for (const f of lifts) for (const m of methods) console.log("event", f, m, JSON.stringify(out.event[f].all[m]));
  for (const m of methods) console.log("windows", m, JSON.stringify(out.windows.all[m]));
  console.log(`bench/results/${name}`);
}
