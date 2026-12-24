// Rules of the label of a channel's ROI over a span (months, quarters, halves, years), on the
// weekly trials.
//   node bench/decisions/span_labels.mjs [--seeds N]
import { isMainThread } from "node:worker_threads";
import { option } from "../lib/args.mjs";
import { writeResult } from "../lib/results.mjs";
import { DEFINITIONS, SEED, answerJobs, fullRun, judged, modelOf, rates, runAll, trialData } from "../lib/trials.mjs";
import * as glue from "../../engine_worker/js/engine.mjs";
import { DEFAULT_SAMPLER } from "../../npm/src/settings.ts";

const RANK = { high: 2, medium: 1, low: 0 };
const lower = (a, b) => (RANK[a] <= RANK[b] ? a : b);
// The width of a span's interval as the labels read an ROI's (MODEL.md "Reliability labels").
const width = (roi) => (roi.q95 / roi.q05 > 6 ? "low" : roi.q95 / roi.q05 > 3 ? "medium" : "high");
const RULES = {
  own: (r) => r.label,
  own_short_medium: (r) => (r.length === "month" ? lower(r.label, "medium") : r.label),
  own_and_width: (r) => lower(r.label, width(r.roi)),
  own_and_width_short_medium: (r) => lower(r.length === "month" ? lower(r.label, "medium") : r.label, width(r.roi)),
};

function runTrial(e, trial) {
  const model = modelOf(e, trial);
  const results = fullRun(e, model);
  const { spans } = trial;
  const found = glue.spans(e, model.channels.length, spans.map((s) => ({ first: s.first, periods: s.days })));
  const rows = [];
  spans.forEach((s, j) => {
    trial.span_truth[j].channels.forEach((truth, i) => {
      if (truth.roi === null) return;
      const roi = found[j].channels[i].roi;
      rows.push({ length: s.length, channel: i, label: results.channels[i].reliability.label, roi: { q05: roi.q05, q50: roi.q50, q95: roi.q95 }, true_roi: truth.roi, ...judged(truth.roi, roi) });
    });
  });
  return { name: trial.name, kind: trial.kind, effect: trial.effect, rows };
}

if (!isMainThread) answerJobs(runTrial);
else {
  const trials = trialData("spans", "--seeds", option("--seeds", 3));
  const done = await runAll(new URL(import.meta.url), trials, (progress, r) => console.log(`${progress} ${r.name}: ${r.rows.length} spans of channels`));

  const all = done.flatMap((t) => t.rows.map((r) => ({ ...r, kind: t.kind, effect: t.effect })));
  const lengths = [...new Set(trials.flatMap((t) => t.spans.map((s) => s.length)))];
  const byRule = Object.fromEntries(
    Object.entries(RULES).map(([name, rule]) => {
      const rows = all.map((r) => ({ ...r, label: rule(r) }));
      return [name, { all: rates(rows), by_length: Object.fromEntries(lengths.map((l) => [l, rates(rows.filter((r) => r.length === l))])) }];
    }),
  );
  const out = {
    sampler: { ...DEFAULT_SAMPLER, seed: SEED },
    definitions: DEFINITIONS,
    rules: {
      own: "the channel's label in the run",
      own_short_medium: "the channel's label, at most medium over a month",
      own_and_width: "the lower of the channel's label and the width of the span's interval (above 6 times low, above 3 medium)",
      own_and_width_short_medium: "both",
    },
    trials: done.length,
    by_rule: byRule,
    runs: done,
  };
  for (const [name, r] of Object.entries(byRule)) {
    console.log(name, JSON.stringify(r.all));
    for (const [l, x] of Object.entries(r.by_length)) console.log("  ", l, JSON.stringify(x));
  }
  writeResult("span_labels", out);
}
