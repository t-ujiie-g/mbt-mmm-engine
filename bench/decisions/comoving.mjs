// A control that jumps with the KPI during an event without being the KPI again: how far it pulls
// the multiplier toward 1, and whether holding it at its usual level tells it apart.
//   node bench/decisions/comoving.mjs [--seeds N]
import { isMainThread } from "node:worker_threads";
import { option } from "../lib/args.mjs";
import { writeResult } from "../lib/results.mjs";
import { median, round3 } from "../lib/stats.mjs";
import { SEED, answerJobs, runAll, trialData } from "../lib/trials.mjs";
import { engine, judged, weekdayOf } from "../lib/event.mjs";
import { DEFAULT_SAMPLER } from "../../npm/src/settings.ts";

const KINDS = ["base", "no_season", "undeclared", "noise_30"];
const CORRELATIONS = [0.8, 0.6, 0.4];
const THRESHOLDS = [1.05, 1.1, 1.15, 1.2, 1.3];

// How far the multiplier moves when the control is held at its usual level, either way.
const moved = (r) => Math.max(r.steady.q50 / r.q50, r.q50 / r.steady.q50);

// One event trial under one control.
function runJob(e, { trial, control }) {
  const { start, length, truth } = trial.event;
  const r = engine(e, trial, trial.dates.map(weekdayOf), start, length, DEFAULT_SAMPLER, null, null, control.series === null ? [] : [control.series]);
  return { name: trial.name, kind: trial.kind, lift: trial.lift, control: control.name, ...judged(truth, { q05: r.q05, q50: r.q50, q95: r.q95 }), steady: r.steady?.[0] ?? null };
}

if (!isMainThread) answerJobs(runJob);
else {
  const seeds = option("--seeds", 3);
  const trials = trialData("comoving", "--seeds", seeds, "--kinds", ...KINDS, "--correlations", ...CORRELATIONS);
  const jobs = trials.flatMap((t) => t.controls.map((control) => ({ trial: { ...t, controls: undefined }, control })));
  const runs = await runAll(new URL(import.meta.url), jobs, (progress, r) =>
    console.log(`${progress} ${r.name} ${r.control}: ${r.q50.toFixed(2)} steady ${r.steady?.q50.toFixed(2) ?? "-"} truth ${r.truth.toFixed(2)}`),
  );
  const summary = Object.fromEntries(
    ["none", ...CORRELATIONS.map((r) => `r${r}`), "noise", "season"].map((name) => [
      name,
      Object.fromEntries(
        ["large", "small", "none"].map((lift) => {
          const list = runs.filter((r) => r.control === name && r.lift === lift);
          const held = list.filter((r) => r.steady !== null);
          return [
            lift,
            {
              runs: list.length,
              truth: round3(median(list.map((r) => r.truth))),
              multiplier: round3(median(list.map((r) => r.q50))),
              missed: list.filter((r) => !r.covered).length,
              ...(held.length === 0
                ? {}
                : {
                    steady: round3(median(held.map((r) => r.steady.q50))),
                    steady_missed: held.filter((r) => !(r.truth >= r.steady.q05 && r.truth <= r.steady.q95)).length,
                    moved: { median: round3(median(held.map(moved))), max: round3(Math.max(...held.map(moved))) },
                    told: Object.fromEntries(THRESHOLDS.map((x) => [x, held.filter((r) => moved(r) >= x).length])),
                  }),
            },
          ];
        }),
      ),
    ]),
  );
  for (const [n, by] of Object.entries(summary)) for (const [f, r] of Object.entries(by)) console.log(n.padEnd(7), f.padEnd(6), JSON.stringify(r));
  writeResult("comoving", { sampler: { ...DEFAULT_SAMPLER, seed: SEED }, kinds: KINDS, seeds, thresholds: THRESHOLDS, summary, runs });
}
