// How often the response curves over a set of periods miss the truth, on every weekly trial.
//   node bench/decisions/curves.mjs [--seeds N] [--thin K] [--runs FILE]
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { isMainThread } from "node:worker_threads";
import { option } from "../lib/args.mjs";
import { writeResult } from "../lib/results.mjs";
import { nearestRank, share } from "../lib/stats.mjs";
import { DEFINITIONS, SEED, answerJobs, judged, modelOf, readTrials, runAll, sample, summarised, trialData } from "../lib/trials.mjs";
import { LEVELS } from "../../engine_worker/js/engine.mjs";
import { DEFAULT_SAMPLER } from "../../npm/src/settings.ts";

const MULTIPLIERS = [0.5, 1, 1.5, 2, 3, 5];
// Months of the last year of the data, by their place among its last 12 months.
const MONTHS = [1, 6, 10];

// One trial: sampled and summarised as bench/decisions/labels.mjs does, and every `thin`-th draw kept.
function runTrial(e, { trial, thin }) {
  const model = modelOf(e, trial);
  const { params: n, chains } = sample(e, model);
  const results = summarised(e, model, chains);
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

// The curves of every run off its draws, and the truth, in the reference (trial_data.py curves):
// one row per trial, channel, set and multiplier.
function curves(runs) {
  const dir = mkdtempSync(join(tmpdir(), "curves-"));
  const input = join(dir, "runs.json");
  writeFileSync(input, JSON.stringify(runs));
  let rows;
  try {
    rows = trialData("curves", input, "--multipliers", ...MULTIPLIERS, "--months", ...MONTHS);
  } catch (error) {
    console.error(`the runs are kept in ${input}: run again with --runs ${input}`);
    throw error;
  }
  rmSync(dir, { recursive: true, force: true });
  return rows;
}

// What the points got right, each judged as bench/decisions/labels.mjs judges an ROI.
function rate(rows) {
  const points = rows.map((row) => judged(row.truth, row));
  const of = (k) => share(points.filter((j) => j[k]).length, rows.length);
  return { points: rows.length, missed: of("missed"), wrong: of("wrong"), right: of("right") };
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
        return [k, { min: s[0], median: nearestRank(s, 0.5), max: s.at(-1) }];
      }));
    })(),
  };
}

if (!isMainThread) answerJobs(runTrial);
else {
  const seeds = option("--seeds", 5);
  const thin = option("--thin", 8);
  const kept = option("--runs", null, String);
  let runs;
  if (kept !== null) runs = JSON.parse(readFileSync(kept, "utf8"));
  else {
    const { trials } = readTrials(0, seeds);
    const jobs = trials.map((trial) => ({ trial, thin }));
    runs = await runAll(new URL(import.meta.url), jobs, (progress, run) => {
      console.log(`${progress} ${run.name}: ${run.labels.join(" ")}`);
    });
  }
  const rows = curves(runs);
  const out = {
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
  console.log(JSON.stringify(out.summary.by_label_inside, null, 1));
  writeResult("curves", out);
}
