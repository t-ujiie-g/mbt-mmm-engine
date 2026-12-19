// Rules of the label of an evaluated event (Phase 12, step 3a): every trial of
// synthetic.event_trials evaluated as an application would. The engine's baseline of the event
// (bench/lib/event.mjs, the default sampler), and of the windows it checks its baseline on
// (synthetic.check_windows: up to four windows of the event's length right before it, each with a
// year of history before it and clear of the declared events; 4 chains of 500 + 500). The label
// of each event is then made under each candidate rule (RULES) from what an application can see
// (the days fitted, the check windows' intervals) and set against the truth. It records no time:
// trials run in parallel threads. Writes bench/results/event_labels.json; with --relabel it makes
// the labels again from the runs that file holds, without running anything.
//
//   node bench/event_labels.mjs [--trials N | --relabel]   (from the repository root; builds npm/ first)
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { execFileSync } from "node:child_process";
import { isMainThread, parentPort, workerData } from "node:worker_threads";
import { root } from "./lib/harness.mjs";
import { SEED, engineCommit, runAll } from "./lib/trials.mjs";
import { WINDOW_SAMPLER, YEAR, evaluated, ratesByRule, readEventTrials } from "./lib/event.mjs";
import { instantiate } from "../engine_worker/js/host.mjs";
import { DEFAULT_SAMPLER } from "../npm/src/settings.ts";

// A check window that says something happened where nothing was declared: its 90% interval
// leaves out 1 (`off`), or its 5% point is above 1 (`up`).
const off = (c) => c.q05 > 1 || c.q95 < 1;
const up = (c) => c.q05 > 1;
// Or leaves out the band 1 ± x: a deviation larger than the advertising's own swings.
const outside = (x) => (c) => c.q05 > 1 + x || c.q95 < 1 - x;

// Low under a year of days fitted; medium without a check window; of the check windows, one
// that `odd` marks makes it medium, two low.
const historyAndChecks = (odd) => (t) => {
  if (t.days_fitted < YEAR) return "low";
  if (t.checks.length === 0) return "medium";
  const n = t.checks.filter((c) => odd(c.engine)).length;
  return n >= 2 ? "low" : n === 1 ? "medium" : "high";
};

// Candidate rules: the label of an event from the days fitted and its check windows.
const RULES = {
  none: () => "high",
  history: (t) => (t.days_fitted < YEAR ? "low" : "high"),
  history_and_checks: historyAndChecks(off),
  history_and_checks_up: historyAndChecks(up),
  history_and_checks_5: historyAndChecks(outside(0.05)),
  history_and_checks_10: historyAndChecks(outside(0.1)),
  history_and_checks_15: historyAndChecks(outside(0.15)),
  history_and_any_check_low: (t) => {
    if (t.days_fitted < YEAR) return "low";
    if (t.checks.length === 0) return "medium";
    return t.checks.some((c) => off(c.engine)) ? "low" : "high";
  },
};

if (!isMainThread) {
  const e = await instantiate(readFileSync(workerData.wasm));
  parentPort.on("message", (trial) => parentPort.postMessage(evaluated(e, trial)));
} else {
  const path = join(root, "bench/results/event_labels.json");
  const relabel = process.argv.includes("--relabel");
  const kept = relabel ? JSON.parse(readFileSync(path, "utf8")) : null;
  let done = kept?.runs;
  if (!relabel) {
    const at = process.argv.indexOf("--trials");
    const trials = readEventTrials(at < 0 ? null : Number(process.argv[at + 1]));
    execFileSync("npm", ["run", "build"], { cwd: join(root, "npm"), stdio: "inherit" });
    const wasm = join(root, "npm/dist/engine.wasm");
    const fmt = (r) => `${r.q50.toFixed(2)} (${r.q05.toFixed(2)}–${r.q95.toFixed(2)})${r.covered ? "" : "×"}`;
    done = await runAll(new URL(import.meta.url), trials, { wasm }, (progress, r) => {
      console.log(`${progress} ${r.name}: truth ${r.event.engine.truth.toFixed(2)} ${fmt(r.event.engine)} | checks ${r.checks.map((c) => fmt(c.engine)).join(" ")}`);
    });
  }

  const byRule = ratesByRule(RULES, done);
  const checks = done.flatMap((t) => t.checks.map((c) => c.engine));
  const out = {
    measured: kept?.measured ?? new Date().toISOString().slice(0, 10),
    engine_commit: kept?.engine_commit ?? engineCommit(),
    samplers: { event: { ...DEFAULT_SAMPLER, seed: SEED }, checks: { ...WINDOW_SAMPLER, seed: SEED } },
    rules: {
      none: "every event high",
      history: "low under a year of days fitted",
      history_and_checks: "low under a year; medium without a check window; of the check windows, one whose interval leaves out 1 makes it medium, two low",
      history_and_checks_up: "as history_and_checks, counting the check windows whose 5% point is above 1",
      history_and_checks_5: "as history_and_checks, counting the check windows whose interval leaves out 1 ± 0.05",
      history_and_checks_10: "as history_and_checks, counting the check windows whose interval leaves out 1 ± 0.1 (decided 2026-12-13)",
      history_and_checks_15: "as history_and_checks, counting the check windows whose interval leaves out 1 ± 0.15",
      history_and_any_check_low: "low under a year; medium without a check window; low if any check window's interval leaves out 1",
    },
    trials: done.length,
    checks: { windows: checks.length, off: checks.filter(off).length, up: checks.filter(up).length, covered: checks.filter((c) => c.covered).length },
    by_rule: byRule,
    runs: done,
  };
  writeFileSync(path, JSON.stringify(out, null, 1) + "\n");
  console.log("checks", JSON.stringify(out.checks));
  for (const [name, r] of Object.entries(byRule)) console.log(name, JSON.stringify(r.all));
  console.log("bench/results/event_labels.json");
}
