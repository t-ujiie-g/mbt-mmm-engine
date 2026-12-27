// How the event's own declared period should stand in the plan of its days: three ways, on every
// event trial.
//   node bench/decisions/event_own_period.mjs [--trials N]
import { isMainThread } from "node:worker_threads";
import { option } from "../lib/args.mjs";
import { writeResult } from "../lib/results.mjs";
import { median, round3 } from "../lib/stats.mjs";
import { SEED, answerJobs, runAll } from "../lib/trials.mjs";
import { NO_UPLIFT, engine, judged, readEventTrials, weekdayOf } from "../lib/event.mjs";
import { DEFAULT_SAMPLER } from "../../npm/src/settings.ts";

const WAYS = { plan_0: null, single: "single", recurring: "recurring" };

function runTrial(e, trial) {
  const weekday = trial.dates.map(weekdayOf);
  const { start, length, truth } = trial.event;
  const ways = Object.fromEntries(Object.entries(WAYS).map(([name, own]) => [name, judged(truth, engine(e, trial, weekday, start, length, DEFAULT_SAMPLER, null, own))]));
  return { name: trial.name, kind: trial.kind, lift: trial.lift, days_fitted: start, ways };
}

// Of a group of evaluations: how often the interval held the truth, the medians of the multiplier
// over the truth, of the log error and of the width, and the events without an uplift (a true
// multiplier below NO_UPLIFT) said to have one.
function rates(rows) {
  const none = rows.filter((r) => r.truth < NO_UPLIFT);
  return {
    events: rows.length,
    covered: round3(rows.filter((r) => r.covered).length / rows.length),
    median_over_truth: round3(median(rows.map((r) => r.q50 / r.truth))),
    median_log_error: round3(median(rows.map((r) => r.log_error))),
    median_width: round3(median(rows.map((r) => r.width))),
    no_uplift_events: none.length,
    false_uplift: none.filter((r) => r.claims).length,
  };
}

if (!isMainThread) answerJobs(runTrial);
else {
  const trials = readEventTrials(option("--trials", null));
  const fmt = (r) => `${r.q50.toFixed(2)} (${r.q05.toFixed(2)}–${r.q95.toFixed(2)})${r.covered ? "" : "×"}`;
  const done = await runAll(new URL(import.meta.url), trials, (progress, r) => {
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
  for (const [way, r] of Object.entries(byWay)) {
    console.log(way, JSON.stringify(r.all));
    for (const [f, x] of Object.entries(r.by_lift)) console.log(" ", f, JSON.stringify(x));
  }
  writeResult("event_own_period", out);
}
