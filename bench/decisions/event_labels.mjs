// Rules of the label of an evaluated event, from the days fitted and its check windows.
//   node bench/decisions/event_labels.mjs [--trials N | --relabel]
import { isMainThread } from "node:worker_threads";
import { writeResult } from "../lib/results.mjs";
import { answerJobs } from "../lib/trials.mjs";
import { EVALUATION_SAMPLERS, YEAR, evaluated, evaluatedTrials, ratesByRule } from "../lib/event.mjs";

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

if (!isMainThread) answerJobs(evaluated);
else {
  const { head, runs: done } = await evaluatedTrials("event_labels", new URL(import.meta.url));
  const byRule = ratesByRule(RULES, done);
  const checks = done.flatMap((t) => t.checks.map((c) => c.engine));
  const out = {
    ...head,
    samplers: EVALUATION_SAMPLERS,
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
  console.log("checks", JSON.stringify(out.checks));
  for (const [name, r] of Object.entries(byRule)) console.log(name, JSON.stringify(r.all));
  writeResult("event_labels", out);
}
