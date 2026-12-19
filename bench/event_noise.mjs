// The label of an evaluated event when the days jump (found on real data, 2026-12-15: a check
// window whose interval is wide passes whatever its median). Every trial of
// synthetic.event_noisy_trials (a lognormal noise of the day, alone and with a lasting shift of
// the level or an undeclared event just before) evaluated as bench/event_labels.mjs does, then
// labelled under the rule decided on 2026-12-13 and under candidates that also read a check
// window's median or its width (RULES). The rates are given for these trials, for the runs
// bench/results/event_labels.json holds, and for both together. It records no time: trials run in
// parallel threads. Writes bench/results/event_noise.json; with --relabel it makes the labels
// again from the runs that file holds, without running anything.
//
//   node bench/event_noise.mjs [--trials N | --relabel]   (from the repository root; builds npm/ first)
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { execFileSync } from "node:child_process";
import { isMainThread, parentPort, workerData } from "node:worker_threads";
import { root } from "./lib/harness.mjs";
import { SEED, engineCommit, runAll } from "./lib/trials.mjs";
import { WINDOW_SAMPLER, YEAR, evaluated, quantile, ratesByRule, readEventTrials } from "./lib/event.mjs";
import { instantiate } from "../engine_worker/js/host.mjs";
import { DEFAULT_SAMPLER } from "../npm/src/settings.ts";

const BAND = 0.1; // EVENT_CHECK_BAND
// A check window is off when its interval leaves out 1 ± BAND, or is not a number.
const off = (c) => !(c.q05 <= 1 + BAND && c.q95 >= 1 - BAND);
// Or when its median is further than `m` from 1, as a ratio.
const medianOff = (m) => (c) => off(c) || !(c.q50 <= 1 + m && c.q50 >= 1 / (1 + m));
// A check window can tell when its interval is no wider than `w` (95% point over 5% point).
const tells = (w) => (c) => c.q95 / c.q05 <= w;

// Low under a year of days fitted; medium without a check window; of the check windows, one that
// is off makes it medium, two low; medium when fewer than `needed` of them can tell.
const rule = (isOff, canTell = () => true, needed = 1) => (t) => {
  if (t.days_fitted < YEAR) return "low";
  if (t.checks.length === 0) return "medium";
  const n = t.checks.filter((c) => isOff(c.engine)).length;
  if (n >= 2) return "low";
  if (n === 1) return "medium";
  return t.checks.filter((c) => canTell(c.engine)).length >= needed ? "high" : "medium";
};

const RULES = {
  band_10: rule(off),
  median_15: rule(medianOff(0.15)),
  median_25: rule(medianOff(0.25)),
  median_40: rule(medianOff(0.4)),
  width_125: rule(off, tells(1.25)),
  width_150: rule(off, tells(1.5)),
  width_200: rule(off, tells(2)),
  width_150_all: rule(off, tells(1.5), 4),
  median_25_width_150: rule(medianOff(0.25), tells(1.5)),
};

const DESCRIPTIONS = {
  band_10: "the rule decided on 2026-12-13: low under a year; medium without a check window; of the check windows, one whose interval leaves out 1 ± 0.1 makes it medium, two low",
  median_15: "as band_10, a check window being off too when its median is not within 1/1.15 to 1.15",
  median_25: "as band_10, a check window being off too when its median is not within 1/1.25 to 1.25",
  median_40: "as band_10, a check window being off too when its median is not within 1/1.4 to 1.4",
  width_125: "as band_10, and medium instead of high when no check window's interval is as narrow as 1.25 (95% point over 5% point) (decided 2026-12-15)",
  width_150: "as width_125, with 1.5",
  width_200: "as width_125, with 2",
  width_150_all: "as width_150, medium unless all four check windows are that narrow",
  median_25_width_150: "median_25 and width_150 together",
};

// JSON has no infinity and no NaN: they are written as strings.
const write = (_, v) => (typeof v === "number" && !Number.isFinite(v) ? String(v) : v);
const read = (_, v) => (v === "Infinity" ? Infinity : v === "NaN" ? NaN : v);

// Of the check windows of `runs`, by type: how many, how often the interval holds the truth, how
// often the window is off under the rule decided, and the median of the widths and of how far the
// medians are from 1 (as a ratio at or above 1).
function checksByType(runs) {
  const kinds = [...new Set(runs.map((t) => t.kind))];
  const mid = (xs) => (xs.length === 0 ? null : Math.round(1000 * quantile([...xs].sort((a, b) => a - b), 0.5)) / 1000);
  return Object.fromEntries(
    kinds.map((k) => {
      const cs = runs.filter((t) => t.kind === k).flatMap((t) => t.checks.map((c) => c.engine));
      return [
        k,
        {
          windows: cs.length,
          covered: cs.filter((c) => c.covered).length,
          off: cs.filter(off).length,
          without_upper_end: cs.filter((c) => c.q95 === Infinity).length,
          not_a_number: cs.filter((c) => Number.isNaN(c.q50)).length,
          width_median: mid(cs.map((c) => c.width).filter(Number.isFinite)),
          median_from_1: mid(cs.map((c) => Math.max(c.q50, 1 / c.q50)).filter(Number.isFinite)),
        },
      ];
    }),
  );
}

if (!isMainThread) {
  const e = await instantiate(readFileSync(workerData.wasm));
  parentPort.on("message", (trial) => parentPort.postMessage(evaluated(e, trial)));
} else {
  const path = join(root, "bench/results/event_noise.json");
  const relabel = process.argv.includes("--relabel");
  const kept = relabel ? JSON.parse(readFileSync(path, "utf8"), read) : null;
  let done = kept?.runs;
  if (!relabel) {
    const at = process.argv.indexOf("--trials");
    const trials = readEventTrials(at < 0 ? null : Number(process.argv[at + 1]), true);
    execFileSync("npm", ["run", "build"], { cwd: join(root, "npm"), stdio: "inherit" });
    const wasm = join(root, "npm/dist/engine.wasm");
    const fmt = (r) => `${r.q50.toFixed(2)} (${r.q05.toFixed(2)}–${r.q95.toFixed(2)})${r.covered ? "" : "×"}`;
    done = await runAll(new URL(import.meta.url), trials, { wasm }, (progress, r) => {
      console.log(`${progress} ${r.name}: truth ${r.event.engine.truth.toFixed(2)} ${fmt(r.event.engine)} | checks ${r.checks.map((c) => fmt(c.engine)).join(" ")}`);
    });
  }

  const quiet = JSON.parse(readFileSync(join(root, "bench/results/event_labels.json"), "utf8"));
  const out = {
    measured: kept?.measured ?? new Date().toISOString().slice(0, 10),
    engine_commit: kept?.engine_commit ?? engineCommit(),
    samplers: { event: { ...DEFAULT_SAMPLER, seed: SEED }, checks: { ...WINDOW_SAMPLER, seed: SEED } },
    rules: DESCRIPTIONS,
    trials: done.length,
    quiet: { from: "bench/results/event_labels.json", engine_commit: quiet.engine_commit, trials: quiet.runs.length },
    checks: checksByType(done),
    by_rule: ratesByRule(RULES, done),
    by_rule_quiet: Object.fromEntries(Object.entries(ratesByRule(RULES, quiet.runs)).map(([name, r]) => [name, { all: r.all, by_type: r.by_type }])),
    by_rule_both: Object.fromEntries(Object.entries(ratesByRule(RULES, [...quiet.runs, ...done])).map(([name, r]) => [name, r.all])),
    runs: done,
  };
  writeFileSync(path, JSON.stringify(out, write, 1) + "\n");
  for (const [k, c] of Object.entries(out.checks)) console.log(k, JSON.stringify(c));
  for (const name of Object.keys(RULES)) {
    console.log(name, "noisy", JSON.stringify(out.by_rule[name].all));
    console.log(name, "both ", JSON.stringify(out.by_rule_both[name]));
  }
  console.log("bench/results/event_noise.json");
}
