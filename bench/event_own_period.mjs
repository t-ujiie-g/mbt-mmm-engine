// How the event's own declared period should stand in the plan of its days (Phase 12, after the
// check on real data of 2026-12-15): every trial of synthetic.event_trials, its event evaluated
// with the engine's baseline (bench/lib/event.mjs, the default sampler) three ways. `plan_0`: the
// event's days are no control's days in the plan (the way the label's rule was measured).
// `single`: the event is a declared period of its own, 0 on every day fitted and 1 on its days in
// the plan. `recurring`: the event is declared under the name of the trial's declared event of
// the history (a rise of 0.8 for 7 days, a year before the event in the trials with two years),
// whose control is then 1 on the event's days in the plan. It records no time: trials run in
// parallel threads. Writes bench/results/event_own_period.json.
//
//   node bench/event_own_period.mjs [--trials N]   (from the repository root; builds npm/ first)
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { execFileSync } from "node:child_process";
import { isMainThread, parentPort, workerData } from "node:worker_threads";
import { root } from "./lib/harness.mjs";
import { SEED, engineCommit, runAll } from "./lib/trials.mjs";
import { engine, judged, quantile, readEventTrials, weekdayOf } from "./lib/event.mjs";
import { instantiate } from "../engine_worker/js/host.mjs";
import { DEFAULT_SAMPLER } from "../npm/src/settings.ts";

const WAYS = { plan_0: null, single: "single", recurring: "recurring" };

function runTrial(e, trial) {
  const weekday = trial.dates.map(weekdayOf);
  const sampler = { chains: DEFAULT_SAMPLER.chains, warmup: DEFAULT_SAMPLER.warmup, draws: DEFAULT_SAMPLER.draws };
  const { start, length, truth } = trial.event;
  const ways = Object.fromEntries(Object.entries(WAYS).map(([name, own]) => [name, judged(truth, engine(e, trial, weekday, start, length, sampler, null, own))]));
  return { name: trial.name, kind: trial.kind, lift: trial.lift, days_fitted: start, ways };
}

// Of a group of evaluations: how often the interval held the truth, the median of the multiplier
// over the truth, of the absolute log error and of the interval's width (95% point over 5%
// point), and among the events without an uplift (a true multiplier below 1.02) how many were
// said to have one.
function rates(rows) {
  const median = (xs) => quantile([...xs].sort((a, b) => a - b), 0.5);
  const round = (x) => Math.round(1000 * x) / 1000;
  const none = rows.filter((r) => r.truth < 1.02);
  return {
    events: rows.length,
    covered: round(rows.filter((r) => r.covered).length / rows.length),
    median_over_truth: round(median(rows.map((r) => r.q50 / r.truth))),
    median_log_error: round(median(rows.map((r) => r.log_error))),
    median_width: round(median(rows.map((r) => r.width))),
    no_uplift_events: none.length,
    false_uplift: none.filter((r) => r.claims).length,
  };
}

if (!isMainThread) {
  const e = await instantiate(readFileSync(workerData.wasm));
  parentPort.on("message", (trial) => parentPort.postMessage(runTrial(e, trial)));
} else {
  const at = process.argv.indexOf("--trials");
  const trials = readEventTrials(at < 0 ? null : Number(process.argv[at + 1]));
  execFileSync("npm", ["run", "build"], { cwd: join(root, "npm"), stdio: "inherit" });
  const fmt = (r) => `${r.q50.toFixed(2)} (${r.q05.toFixed(2)}–${r.q95.toFixed(2)})${r.covered ? "" : "×"}`;
  const done = await runAll(new URL(import.meta.url), trials, { wasm: join(root, "npm/dist/engine.wasm") }, (progress, r) => {
    console.log(`${progress} ${r.name}: truth ${r.ways.plan_0.truth.toFixed(2)} | ${Object.entries(r.ways).map(([k, v]) => `${k} ${fmt(v)}`).join(" | ")}`);
  });
  const lifts = [...new Set(done.map((t) => t.lift))];
  const byWay = Object.fromEntries(
    Object.keys(WAYS).map((way) => [
      way,
      { all: rates(done.map((t) => t.ways[way])), by_lift: Object.fromEntries(lifts.map((f) => [f, rates(done.filter((t) => t.lift === f).map((t) => t.ways[way]))])) },
    ]),
  );
  const out = {
    measured: new Date().toISOString().slice(0, 10),
    engine_commit: engineCommit(),
    sampler: { ...DEFAULT_SAMPLER, seed: SEED },
    ways: {
      plan_0: "the event's days are no control's days in the plan",
      single: "the event is a declared period of its own: 0 on the days fitted, 1 on its days in the plan",
      recurring: "the event is declared under the name of the declared event of the history, whose control is 1 on its days in the plan",
    },
    trials: done.length,
    by_way: byWay,
    runs: done,
  };
  writeFileSync(join(root, "bench/results/event_own_period.json"), JSON.stringify(out, null, 1) + "\n");
  for (const [way, r] of Object.entries(byWay)) {
    console.log(way, JSON.stringify(r.all));
    for (const [f, x] of Object.entries(r.by_lift)) console.log(" ", f, JSON.stringify(x));
  }
  console.log("bench/results/event_own_period.json");
}
