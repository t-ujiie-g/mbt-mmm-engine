// How often the labels are wrong (Phase 9): every trial of bench/reference/synthetic.py (types of
// data × a large and a small effect × seeds, true values known) run as the application runs it —
// the default priors, or for a count KPI the prior of the paid channels from the KPI and spend
// totals; the engine's default baseline; the default sampler (4 chains of 1,000 + 2,000
// transitions, seed 1) — through the exports the workers call (the engine wasm of npm/dist, in
// Node). Each channel's label is set against what the run got right, and the rates are counted
// per type and effect. It records no time: trials run in parallel threads, and the results do
// not depend on that. Writes bench/results/labels.json, or with --first-seed F
// bench/results/labels-seeds-F-L.json (seeds F to L), for a check on seeds the rules were not
// chosen on.
//
//   node bench/labels.mjs [--seeds N] [--first-seed F]   (from the repository root; builds npm/ first)
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { isMainThread, parentPort, workerData } from "node:worker_threads";
import { execFileSync } from "node:child_process";
import { root } from "./lib/harness.mjs";
import { DEFINITIONS, SEED, engineCommit, fullRun, judged, modelOf, rates, readTrials, runAll } from "./lib/trials.mjs";
import { instantiate } from "../engine_worker/js/host.mjs";
import { DEFAULT_SAMPLER } from "../npm/src/settings.ts";

// One trial: its model as the application builds it, sampled and summarised.
function runTrial(e, trial) {
  const results = fullRun(e, modelOf(e, trial));
  const kpiTotal = trial.kpi.reduce((a, b) => a + b, 0);
  return {
    name: trial.name,
    kind: trial.kind,
    effect: trial.effect,
    periods: trial.kpi.length,
    run: { data_level: results.run.data_level, flags: results.run.flags, divergent: results.run.divergent },
    baseline_share: { true: 1 - trial.true.share.reduce((a, b) => a + b, 0), estimated: results.baseline.reduce((a, s) => a + s.mean, 0) / kpiTotal },
    channels: results.channels.map((c, i) => {
      const { q05, q50, q95 } = c.roi;
      return {
        name: trial.channels[i],
        true_roi: trial.true.roi[i],
        roi: { q05, q50, q95 },
        label: c.reliability.label,
        flags: c.reliability.flags,
        ...judged(trial.true.roi[i], c.roi),
      };
    }),
  };
}

if (!isMainThread) {
  const e = await instantiate(readFileSync(workerData.wasm));
  parentPort.on("message", (trial) => parentPort.postMessage(runTrial(e, trial)));
} else {
  const option = (name, fallback) => {
    const at = process.argv.indexOf(name);
    return at < 0 ? fallback : Number(process.argv[at + 1]);
  };
  const firstSeed = option("--first-seed", 0);
  const { seeds: seedRange, trials } = readTrials(firstSeed, option("--seeds", null));
  execFileSync("npm", ["run", "build"], { cwd: join(root, "npm"), stdio: "inherit" });
  const wasm = join(root, "npm/dist/engine.wasm");
  const done = await runAll(new URL(import.meta.url), trials, { wasm }, (progress, result) => {
    const labels = result.channels.map((c) => `${c.label}${c.wrong ? "(wrong)" : ""}`).join(" ");
    console.log(`${progress} ${result.name}: ${labels}`);
  });

  const channelsOf = (keep) => done.filter(keep).flatMap((t) => t.channels);
  const kinds = [...new Set(done.map((t) => t.kind))];
  const effects = [...new Set(done.map((t) => t.effect))];
  const byType = Object.fromEntries(
    kinds.map((kind) => [kind, Object.fromEntries(effects.map((effect) => [effect, rates(channelsOf((t) => t.kind === kind && t.effect === effect))]))]),
  );
  const out = {
    measured: new Date().toISOString().slice(0, 10),
    engine_commit: engineCommit(),
    sampler: { ...DEFAULT_SAMPLER, seed: SEED },
    trial_seeds: seedRange,
    definitions: DEFINITIONS,
    trials: done.length,
    all: rates(channelsOf(() => true)),
    by_effect: Object.fromEntries(effects.map((effect) => [effect, rates(channelsOf((t) => t.effect === effect))])),
    by_type: byType,
    runs: done,
  };
  const file = firstSeed === 0 ? "labels.json" : `labels-seeds-${seedRange[0]}-${seedRange[1]}.json`;
  writeFileSync(join(root, "bench/results", file), JSON.stringify(out, null, 1) + "\n");
  console.log(JSON.stringify(out.all));
  for (const [kind, row] of Object.entries(byType)) {
    for (const [effect, r] of Object.entries(row)) {
      console.log(`${kind} ${effect}: high ${r.labels.high} medium ${r.labels.medium} low ${r.labels.low} | wrong ${r.wrong}/${r.channels} | wrong among high ${r.wrong_among_high} | among high+medium ${r.wrong_among_high_or_medium} | right not high ${r.right_not_high}`);
    }
  }
  console.log(`bench/results/${file}`);
}
