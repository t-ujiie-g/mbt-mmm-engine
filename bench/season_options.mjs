// Whether a channel's ROI moves with how the season is modelled (Phase 9, step 3): every trial of
// bench/reference/synthetic.py run as bench/labels.mjs runs it, under the default baseline and
// three others — Fourier order 4, order 6 (at most half the periods of a year), and twice as many
// knots (two a year, plus one). Each setting gets a quick estimate and a full run. Per channel: its
// ROI under each, the spread (largest median over smallest) of the full runs and of the quick
// estimates, and how far they agree. Then what a rule "spread above S keeps a channel from high"
// (or makes it low) would do to the rates of bench/labels.mjs, for several S. It records no time.
// Writes bench/results/season_options.json.
//
//   node bench/season_options.mjs [--seeds N] [--first-seed F]   (from the repository root)
import { execFileSync } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { isMainThread, parentPort, workerData } from "node:worker_threads";
import { root } from "./lib/harness.mjs";
import { DEFINITIONS, SEED, engineCommit, fullRun, judged, modelOf, rates, readTrials, runAll } from "./lib/trials.mjs";
import * as glue from "../engine_worker/js/engine.mjs";
import { instantiate } from "../engine_worker/js/host.mjs";
import { DEFAULT_SAMPLER } from "../npm/src/settings.ts";

const SETTINGS = ["default", "fourier_4", "fourier_6", "knots_2"];
const SPREADS = [1.25, 1.33, 1.5, 1.75, 2];

// The baselines tried on `T` periods of which a year has `perYear`.
function baselines(e, T, perYear) {
  const d = glue.defaultConfig(e, T, perYear);
  const P = Math.floor(perYear);
  return {
    default: d,
    fourier_4: { ...d, fourier_order: Math.min(4, Math.floor(P / 2)) },
    fourier_6: { ...d, fourier_order: Math.min(6, Math.floor(P / 2)) },
    knots_2: { ...d, n_knots: Math.max(2, Math.round((2 * T) / P) + 1) },
  };
}

function runTrial(e, trial) {
  const C = trial.spend.length;
  const settings = {};
  for (const [key, config] of Object.entries(baselines(e, trial.kpi.length, trial.periods_per_year))) {
    const model = modelOf(e, trial, config);
    glue.build(e, model);
    const quick = glue.quick(e);
    const results = fullRun(e, model);
    settings[key] = {
      config,
      // The first C unconstrained coordinates are the log ROI of the channels.
      quick_roi: Array.from({ length: C }, (_, i) => Math.exp(quick[i])),
      roi: results.channels.map((c) => ({ q05: c.roi.q05, q50: c.roi.q50, q95: c.roi.q95 })),
      labels: results.channels.map((c) => c.reliability.label),
    };
  }
  const spread = (values) => Math.max(...values) / Math.min(...values);
  return {
    name: trial.name,
    kind: trial.kind,
    effect: trial.effect,
    settings,
    channels: trial.channels.map((name, i) => ({
      name,
      true_roi: trial.true.roi[i],
      label: settings.default.labels[i],
      ...judged(trial.true.roi[i], settings.default.roi[i]),
      spread_full: spread(SETTINGS.map((s) => settings[s].roi[i].q50)),
      spread_quick: spread(SETTINGS.map((s) => settings[s].quick_roi[i])),
    })),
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
  const { seeds: seedRange, trials } = readTrials(option("--first-seed", 0), option("--seeds", null));
  execFileSync("npm", ["run", "build"], { cwd: join(root, "npm"), stdio: "inherit" });
  const done = await runAll(new URL(import.meta.url), trials, { wasm: join(root, "npm/dist/engine.wasm") }, (progress, r) => console.log(`${progress} ${r.name}`));

  const channels = done.flatMap((t) => t.channels.map((c) => ({ ...c, kind: t.kind })));
  // The rates with channels whose spread is above `limit` lowered to `to`.
  const lowered = (key, limit, to) =>
    channels.map((c) => (c.label === "low" || !(c[key] > limit) ? c : { ...c, label: to === "low" || c.label === "medium" ? to : "medium" }));
  const byType = (rows) => Object.fromEntries([...new Set(rows.map((c) => c.kind))].map((kind) => [kind, rates(rows.filter((c) => c.kind === kind))]));
  const rules = [{ rule: "none", ...rates(channels), by_type: byType(channels) }];
  for (const key of ["spread_full", "spread_quick"]) {
    for (const to of ["medium", "low"]) {
      for (const limit of SPREADS) {
        const rows = lowered(key, limit, to);
        rules.push({ rule: `${key} > ${limit} to ${to}`, ...rates(rows), by_type: byType(rows) });
      }
    }
  }
  const sortedGap = channels.map((c) => Math.abs(Math.log(c.spread_quick / c.spread_full))).sort((a, b) => a - b);
  const out = {
    measured: new Date().toISOString().slice(0, 10),
    engine_commit: engineCommit(),
    sampler: { ...DEFAULT_SAMPLER, seed: SEED },
    trial_seeds: seedRange,
    settings: SETTINGS,
    definitions: {
      ...DEFINITIONS,
      spread: "the largest median ROI over the smallest, across the settings",
      quick_full_gap: "|log(spread_quick / spread_full)| over the channels: median and 90% point",
    },
    quick_full_gap: { median: sortedGap[Math.floor(sortedGap.length / 2)], q90: sortedGap[Math.floor(0.9 * sortedGap.length)] },
    rules,
    runs: done,
  };
  writeFileSync(join(root, "bench/results/season_options.json"), JSON.stringify(out, null, 1) + "\n");
  for (const r of rules) {
    console.log(`${r.rule.padEnd(28)} high ${r.labels.high} | wrong among high ${r.wrong_among_high} | among high+medium ${r.wrong_among_high_or_medium} | right not high ${r.right_not_high}`);
  }
  console.log(`quick vs full spread: ${JSON.stringify(out.quick_full_gap)}`);
  console.log("bench/results/season_options.json");
}
