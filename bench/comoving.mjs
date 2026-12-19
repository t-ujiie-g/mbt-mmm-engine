// A control that jumps with the KPI during an event without being the KPI again (PROGRESS.md "催しと
// 一緒に動いた列"): how far it pulls the multiplier of the event toward 1, and whether the multiplier
// read again with that control held at its usual level (its mean over the 56 days before) tells it
// apart from a control that has nothing to do with the event. Event trials of synthetic.py, each
// without a control ("none"), with the KPI plus noise at correlations 0.8, 0.6 and 0.4
// (synthetic.kpi_like_control) and with two unrelated ones (synthetic.unrelated_control: "noise",
// and "season" with a yearly wave). Records no time: runs go in parallel threads. Writes
// bench/results/comoving.json.
//
//   node bench/comoving.mjs [--seeds N]   (from the repository root; builds npm/ first)
import { execFileSync } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { isMainThread, parentPort, workerData } from "node:worker_threads";
import { root } from "./lib/harness.mjs";
import { SEED, engineCommit, runAll } from "./lib/trials.mjs";
import { engine, judged, quantile, weekdayOf } from "./lib/event.mjs";
import { instantiate } from "../engine_worker/js/host.mjs";
import { DEFAULT_SAMPLER } from "../npm/src/settings.ts";

const KINDS = ["base", "no_season", "undeclared", "noise_30"];
const CORRELATIONS = [0.8, 0.6, 0.4];
const THRESHOLDS = [1.05, 1.1, 1.15, 1.2, 1.3];

function readTrials(seeds) {
  const script = `
import json
import synthetic as s
out = []
for k in ${JSON.stringify(KINDS)}:
    for f in s.EVENT_LIFTS:
        for seed in range(${seeds}):
            d = s.event_trial(k, f, seed)
            t = len(d["kpi"])
            d["controls"] = [{"name": "none", "series": None}]
            d["controls"] += [{"name": f"r{r}", "series": s.kpi_like_control(d["kpi"], r, seed).tolist()} for r in ${JSON.stringify(CORRELATIONS)}]
            d["controls"] += [{"name": n, "series": s.unrelated_control(t, seed, w).tolist()} for n, w in (("noise", 0.0), ("season", 0.3))]
            d["kpi"] = d["kpi"].tolist(); d["spend"] = d["spend"].tolist(); d.pop("true")
            out.append(d)
print(json.dumps(out))`;
  return JSON.parse(execFileSync("python3", ["-c", script], { cwd: join(root, "bench/reference"), encoding: "utf8", maxBuffer: 1 << 29 }));
}

// How far the multiplier moves when the control is held at its usual level, either way.
const moved = (r) => Math.max(r.steady.q50 / r.q50, r.q50 / r.steady.q50);

if (!isMainThread) {
  const e = await instantiate(readFileSync(workerData.wasm));
  parentPort.on("message", ({ trial, control }) => {
    const { start, length, truth } = trial.event;
    const r = engine(e, trial, trial.dates.map(weekdayOf), start, length, DEFAULT_SAMPLER, null, null, control.series === null ? [] : [control.series]);
    parentPort.postMessage({ name: trial.name, kind: trial.kind, lift: trial.lift, control: control.name, ...judged(truth, { q05: r.q05, q50: r.q50, q95: r.q95 }), steady: r.steady?.[0] ?? null });
  });
} else {
  const at = process.argv.indexOf("--seeds");
  const seeds = at < 0 ? 3 : Number(process.argv[at + 1]);
  const trials = readTrials(seeds);
  const jobs = trials.flatMap((t) => t.controls.map((control) => ({ trial: { ...t, controls: undefined }, control })));
  execFileSync("npm", ["run", "build"], { cwd: join(root, "npm"), stdio: "inherit" });
  const runs = await runAll(new URL(import.meta.url), jobs, { wasm: join(root, "npm/dist/engine.wasm") }, (progress, r) =>
    console.log(`${progress} ${r.name} ${r.control}: ${r.q50.toFixed(2)} steady ${r.steady?.q50.toFixed(2) ?? "-"} truth ${r.truth.toFixed(2)}`),
  );
  const median = (xs) => quantile([...xs].sort((a, b) => a - b), 0.5);
  const round = (x) => Math.round(1000 * x) / 1000;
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
              truth: round(median(list.map((r) => r.truth))),
              multiplier: round(median(list.map((r) => r.q50))),
              missed: list.filter((r) => !r.covered).length,
              ...(held.length === 0
                ? {}
                : {
                    steady: round(median(held.map((r) => r.steady.q50))),
                    steady_missed: held.filter((r) => !(r.truth >= r.steady.q05 && r.truth <= r.steady.q95)).length,
                    moved: { median: round(median(held.map(moved))), max: round(Math.max(...held.map(moved))) },
                    told: Object.fromEntries(THRESHOLDS.map((x) => [x, held.filter((r) => moved(r) >= x).length])),
                  }),
            },
          ];
        }),
      ),
    ]),
  );
  const out = { measured: new Date().toISOString().slice(0, 10), engine_commit: engineCommit(), sampler: { ...DEFAULT_SAMPLER, seed: SEED }, kinds: KINDS, seeds, thresholds: THRESHOLDS, summary, runs };
  writeFileSync(join(root, "bench/results/comoving.json"), JSON.stringify(out, null, 1) + "\n");
  for (const [n, by] of Object.entries(summary)) for (const [f, r] of Object.entries(by)) console.log(n.padEnd(7), f.padEnd(6), JSON.stringify(r));
}
