// How often the response curves miss the truth: every trial of bench/labels.mjs (types of data × a
// large and a small effect × seeds, true curves known) run as the application runs it, and the
// curve of each channel over a set of periods P read off its draws by the reference
// (`period_curves`, MODEL.md "Response curves over periods"). The sets are the whole data, three
// months of the last year one by one, and the three together; the multipliers 0.5 to 5. Each
// point is judged against synthetic.curve_truth as bench/labels.mjs judges an ROI, and marked
// inside or outside the spend seen (`b_P`: past it, m times the largest variable of a period in P
// passes the largest of the data). Rates by
// label, inside or outside, set and multiplier: bench/results/curves.json. It records no time:
// trials run in parallel threads.
//
//   node bench/curves.mjs [--seeds N] [--thin K] [--runs FILE]   (from the repository root; builds npm/ first)
//
// --runs reads the runs of an earlier invocation kept where it says, when the reference failed.
import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { isMainThread, parentPort, workerData } from "node:worker_threads";
import { root } from "./lib/harness.mjs";
import { DEFINITIONS, SEED, engineCommit, modelOf, readTrials, runAll } from "./lib/trials.mjs";
import * as glue from "../engine_worker/js/engine.mjs";
import { instantiate } from "../engine_worker/js/host.mjs";
import { DEFAULT_MULTIPLIERS, DEFAULT_SAMPLER } from "../npm/src/settings.ts";

const MULTIPLIERS = [0.5, 1, 1.5, 2, 3, 5];
// Months of the last year of the data, by their place among its last 12 months.
const MONTHS = [1, 6, 10];
const LEVELS = ["high", "medium", "low"];

// One trial: sampled and summarised as bench/labels.mjs does, and every `thin`-th draw kept.
function runTrial(e, { trial, thin }) {
  const model = modelOf(e, trial);
  const n = glue.build(e, model);
  const chains = [];
  for (let c = 0; c < DEFAULT_SAMPLER.chains; c++) {
    chains.push(glue.chain(e, { seed: SEED, chain: c, warmup: DEFAULT_SAMPLER.warmup, draws: DEFAULT_SAMPLER.draws, targetAccept: DEFAULT_SAMPLER.targetAccept }));
  }
  glue.build(e, model);
  const results = glue.summarise(e, chains, [...DEFAULT_MULTIPLIERS], model.kpi.length, model.channels.length);
  const draws = [];
  for (const chain of chains) {
    for (let d = 0; d < chain.draws.length / n; d += thin) draws.push(Array.from(chain.draws.subarray(d * n, (d + 1) * n)));
  }
  return {
    name: trial.name,
    kind: trial.kind,
    effect: trial.effect,
    seed: Number(trial.name.split("_").at(-1)),
    labels: results.channels.map((c) => c.reliability.label),
    totals: results.channels.map((c) => c.contribution.q50),
    draws,
  };
}

// The curves of every run off its draws, and the truth, in the reference (NumPy): one row per
// trial, channel, set and multiplier.
function curves(runs) {
  const dir = mkdtempSync(join(tmpdir(), "curves-"));
  const input = join(dir, "runs.json");
  writeFileSync(input, JSON.stringify(runs));
  const script = `
import json, sys
import numpy as np

import model_reference as model
import post_reference as post
import synthetic as s

MULTIPLIERS = ${JSON.stringify(MULTIPLIERS)}
MONTHS = ${JSON.stringify(MONTHS)}
runs = json.load(open(sys.argv[1]))
rows = []
for run in runs:
    d = s.trial(run["kind"], run["effect"], run["seed"])
    t = len(d["kpi"])
    dataset = {"kpi": d["kpi"], "spend": d["spend"], "dates": d["dates"], "config": model.default_config(t, d["periods_per_year"]), "controls": {}}
    data = s.model_data(dataset)
    draws = np.array(run["draws"])
    assert draws.shape[1] == data.n_params, (draws.shape, data.n_params)
    months = sorted({x[:7] for x in d["dates"]})[-12:]
    sets = {"all": list(range(t))}
    for k in MONTHS:
        # Data under a year (the type "short") takes the months at the same places among those it has.
        sets[f"month_{k}"] = [i for i, x in enumerate(d["dates"]) if x[:7] == months[k * len(months) // 12]]
    sets["three"] = sorted(sum((sets[f"month_{k}"] for k in MONTHS), []))
    for name, periods in sets.items():
        truth = s.curve_truth(d, periods, MULTIPLIERS)
        # The curves as the engine computes them (MODEL.md "Response curves over periods"): the
        # reference's own, its summary and its end of the spend seen included.
        for c in post.period_curves(draws, data, d["spend"], periods, MULTIPLIERS):
            i = c["channel"]
            for k, m in enumerate(MULTIPLIERS):
                rows.append({"name": run["name"], "kind": run["kind"], "effect": run["effect"], "channel": i, "label": run["labels"][i],
                             "set": name, "periods": len(periods), "m": m, "boundary": c["boundary"], "inside": m <= c["boundary"],
                             "truth": truth[i][k], "q05": float(c["curve"]["q05"][k]), "q50": float(c["curve"]["q50"][k]), "q95": float(c["curve"]["q95"][k])})
print(json.dumps(rows))
`;
  let rows;
  try {
    rows = JSON.parse(execFileSync(join(root, ".venv/bin/python"), ["-c", script, input], { cwd: join(root, "bench/reference"), encoding: "utf8", maxBuffer: 1 << 30 }));
  } catch (error) {
    console.error(`the runs are kept in ${input}: run again with --runs ${input}`);
    throw error;
  }
  rmSync(dir, { recursive: true, force: true });
  return rows;
}

// What a point got right, as bench/labels.mjs judges an ROI (lib/trials.mjs `judged`).
function judge(row) {
  const missed = row.truth < row.q05 || row.truth > row.q95;
  const off = Math.abs(row.q50 / row.truth - 1);
  return { missed, wrong: missed || off > 0.5, right: !missed && off <= 0.25 };
}

function rate(rows) {
  const judged = rows.map(judge);
  const share = (k) => (rows.length === 0 ? null : Math.round((1000 * judged.filter((j) => j[k]).length) / rows.length) / 1000);
  return { points: rows.length, missed: share("missed"), wrong: share("wrong"), right: share("right") };
}

function summary(rows) {
  const by = (keys) => {
    const out = {};
    for (const row of rows) {
      const key = keys.map((k) => `${k}=${row[k]}`).join(" ");
      (out[key] ??= []).push(row);
    }
    return Object.fromEntries(Object.entries(out).map(([k, v]) => [k, rate(v)]));
  };
  const setKind = (r) => ({ ...r, scope: r.set === "all" ? "all" : r.set === "three" ? "three" : "month" });
  const scoped = rows.map(setKind);
  return {
    by_label: Object.fromEntries(LEVELS.map((l) => [l, rate(rows.filter((r) => r.label === l))])),
    by_label_inside: by(["label", "inside"]),
    by_label_scope_inside: (() => {
      const out = {};
      for (const r of scoped) (out[`label=${r.label} scope=${r.scope} inside=${r.inside}`] ??= []).push(r);
      return Object.fromEntries(Object.entries(out).map(([k, v]) => [k, rate(v)]));
    })(),
    by_label_m: by(["label", "m"]),
    by_label_effect: by(["label", "effect"]),
    by_kind_inside: by(["kind", "inside"]),
    // The boundary of the sets of one month and of the whole data, over the channels.
    boundaries: (() => {
      const out = {};
      for (const r of scoped) if (r.m === 1) (out[r.scope] ??= []).push(r.boundary);
      return Object.fromEntries(Object.entries(out).map(([k, v]) => {
        const s = [...v].sort((a, b) => a - b);
        return [k, { min: s[0], median: s[Math.floor(s.length / 2)], max: s.at(-1) }];
      }));
    })(),
  };
}

if (!isMainThread) {
  const e = await instantiate(readFileSync(workerData.wasm));
  parentPort.on("message", (job) => parentPort.postMessage(runTrial(e, job)));
} else {
  const option = (name, fallback) => {
    const at = process.argv.indexOf(name);
    return at < 0 ? fallback : Number(process.argv[at + 1]);
  };
  const seeds = option("--seeds", 5);
  const thin = option("--thin", 8);
  const at = process.argv.indexOf("--runs");
  let runs;
  if (at >= 0) runs = JSON.parse(readFileSync(process.argv[at + 1], "utf8"));
  else {
    const { trials } = readTrials(0, seeds);
    execFileSync("npm", ["run", "build"], { cwd: join(root, "npm"), stdio: "inherit" });
    const wasm = join(root, "npm/dist/engine.wasm");
    const jobs = trials.map((trial) => ({ trial, thin }));
    runs = await runAll(new URL(import.meta.url), jobs, { wasm }, (progress, run) => {
      console.log(`${progress} ${run.name}: ${run.labels.join(" ")}`);
    });
  }
  const rows = curves(runs);
  const out = {
    measured: new Date().toISOString().slice(0, 10),
    engine_commit: engineCommit(),
    sampler: { ...DEFAULT_SAMPLER, seed: SEED, thin },
    trials: { count: runs.length, seeds },
    multipliers: MULTIPLIERS,
    sets: { all: "every period", month_k: `the k-th of the last 12 months (k in ${MONTHS.join(", ")}): the periods that start in it`, three: "those three months together" },
    definitions: {
      ...DEFINITIONS,
      inside: "m is at most the end of the spend seen b_P (MODEL.md): m times the largest variable of a period in the set is at most the largest of the data",
      point: "one trial, channel, set and multiplier; a set where the channel has no spend is left out",
    },
    summary: summary(rows),
    rows,
  };
  writeFileSync(join(root, "bench/results/curves.json"), JSON.stringify(out, null, 1) + "\n");
  console.log(JSON.stringify(out.summary.by_label_inside, null, 1));
}
