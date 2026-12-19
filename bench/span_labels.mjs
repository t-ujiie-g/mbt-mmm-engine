// Rules of the label of a channel's ROI over a span (Phase 12, step 4): every trial of
// bench/reference/synthetic.py (the trials of bench/labels.mjs, `--seeds` of them) run as the
// application runs it (bench/lib/trials.mjs), then read over its months, quarters, halves and
// years (MODEL.md "Results over a span"). Each span's ROI of each channel with spend in it is set
// against the truth (synthetic.span_truth), and the label of the span is made under each
// candidate rule (RULES) from what an application can see: the channel's label in the run, the
// length of the span and the width of the span's interval. It records no time: trials run in
// parallel threads. Writes bench/results/span_labels.json.
//
//   node bench/span_labels.mjs [--seeds N]   (from the repository root; builds npm/ first)
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { execFileSync } from "node:child_process";
import { isMainThread, parentPort, workerData } from "node:worker_threads";
import { root } from "./lib/harness.mjs";
import { DEFINITIONS, SEED, engineCommit, judged, modelOf, rates, runAll } from "./lib/trials.mjs";
import * as glue from "../engine_worker/js/engine.mjs";
import { instantiate } from "../engine_worker/js/host.mjs";
import { DEFAULT_MULTIPLIERS, DEFAULT_SAMPLER } from "../npm/src/settings.ts";

// The spans of a trial of `T` periods with `P` periods a year: months (a twelfth of a year,
// rounded), quarters, halves and years, each covering the data from its first period.
const LENGTHS = { month: 1 / 12, quarter: 1 / 4, half: 1 / 2, year: 1 };
function spansOf(T, P) {
  const out = [];
  for (const [name, fraction] of Object.entries(LENGTHS)) {
    const n = Math.max(1, Math.round(P * fraction));
    for (let first = 0; first + n <= T; first += n) out.push({ length: name, first, days: n });
  }
  return out;
}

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
  glue.build(e, model);
  const chains = [];
  for (let c = 0; c < DEFAULT_SAMPLER.chains; c++) {
    chains.push(glue.chain(e, { seed: SEED, chain: c, warmup: DEFAULT_SAMPLER.warmup, draws: DEFAULT_SAMPLER.draws, targetAccept: DEFAULT_SAMPLER.targetAccept }));
  }
  glue.build(e, model);
  const results = glue.summarise(e, chains, [...DEFAULT_MULTIPLIERS], model.kpi.length, model.channels.length);
  const spans = spansOf(trial.kpi.length, Math.floor(trial.periods_per_year));
  const found = glue.spans(e, model.channels.length, spans.map((s) => [s.first, s.days]));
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

if (!isMainThread) {
  const e = await instantiate(readFileSync(workerData.wasm));
  parentPort.on("message", (trial) => parentPort.postMessage(runTrial(e, trial)));
} else {
  const at = process.argv.indexOf("--seeds");
  const seeds = at < 0 ? 3 : Number(process.argv[at + 1]);
  const lengths = JSON.stringify(LENGTHS);
  const script = [
    "import json, synthetic",
    `lengths = json.loads('${lengths}')`,
    "def spans(t, p):",
    "    out = []",
    "    for f in lengths.values():",
    "        n = max(1, round(p * f))",
    "        out += [(a, n) for a in range(0, t - n + 1, n)]",
    "    return out",
    `out = [synthetic.trial(k, f, s) for k in synthetic.TRIAL_KINDS for f in synthetic.TRIAL_EFFECTS for s in range(${seeds})]`,
    "for d in out:",
    "    d['span_truth'] = synthetic.span_truth(d, spans(len(d['kpi']), int(d['periods_per_year'])))",
    "    d['spend'] = d['spend'].T.tolist(); d['kpi'] = d['kpi'].tolist(); d.pop('contribution')",
    "print(json.dumps(out))",
  ].join("\n");
  const trials = JSON.parse(execFileSync("python3", ["-c", script], { cwd: join(root, "bench/reference"), encoding: "utf8", maxBuffer: 1 << 28 }));
  execFileSync("npm", ["run", "build"], { cwd: join(root, "npm"), stdio: "inherit" });
  const wasm = join(root, "npm/dist/engine.wasm");
  const done = await runAll(new URL(import.meta.url), trials, { wasm }, (progress, r) => console.log(`${progress} ${r.name}: ${r.rows.length} spans of channels`));

  const all = done.flatMap((t) => t.rows.map((r) => ({ ...r, kind: t.kind, effect: t.effect })));
  const byRule = Object.fromEntries(
    Object.entries(RULES).map(([name, rule]) => {
      const rows = all.map((r) => ({ ...r, label: rule(r) }));
      return [name, { all: rates(rows), by_length: Object.fromEntries(Object.keys(LENGTHS).map((l) => [l, rates(rows.filter((r) => r.length === l))])) }];
    }),
  );
  const out = {
    measured: new Date().toISOString().slice(0, 10),
    engine_commit: engineCommit(),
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
  writeFileSync(join(root, "bench/results/span_labels.json"), JSON.stringify(out, null, 1) + "\n");
  for (const [name, r] of Object.entries(byRule)) {
    console.log(name, JSON.stringify(r.all));
    for (const [l, x] of Object.entries(r.by_length)) console.log("  ", l, JSON.stringify(x));
  }
  console.log("bench/results/span_labels.json");
}
