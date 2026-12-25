//   node bench/decisions/geo_labels.mjs --seeds N [--first-seed F] [--default-sampler] [--every K]
//   node bench/decisions/geo_labels.mjs --seeds N --eta-sd X --out DIR   (eta ~ HalfNormal(X); its wasm goes to DIR)
//   node bench/decisions/geo_labels.mjs --seeds N --noise shared|own
import { existsSync, renameSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { isMainThread, workerData } from "node:worker_threads";
import { flag, option } from "../lib/args.mjs";
import { checkDiagnostics, essBulk, rhat } from "../lib/diagnostics.mjs";
import { buildEntryWith, replaced } from "../lib/harness.mjs";
import { engineCommit, readResult, resultFile, stringify } from "../lib/results.mjs";
import { quantile, short, sum } from "../lib/stats.mjs";
import { SEED, answerJobs, chainOptions, modelOf, runAll, sample, summarised, trialData } from "../lib/trials.mjs";
import * as glue from "../../engine_worker/js/engine.mjs";
import { DEFAULT_SAMPLER } from "../../npm/src/settings.ts";

// Half the default warm-up and draws; --default-sampler checks on some trials that the labels hold.
const SHORT_SAMPLER = { ...DEFAULT_SAMPLER, warmup: 500, draws: 1000 };
const ENGINE = "_build/wasm-gc/release/build/engine_worker/engine_worker.wasm";
const quantiles = (values) => {
  const sorted = Float64Array.from(values).sort();
  return { q05: short(quantile(sorted, 0.05)), q50: short(quantile(sorted, 0.5)), q95: short(quantile(sorted, 0.95)) };
};

// What the labels read of a run, from the draws alone: the effect coordinate of a channel is its
// log ROI, and its total over the KPI is its share, in every draw of a national or a geo model.
function measured(chains, params, C, kpiTotal, spendTotals, roiSd) {
  const draws = chains[0].draws.length / params;
  const series = (p) => chains.map((c) => Float64Array.from({ length: draws }, (_, d) => c.draws[d * params + p]));
  const pooled = (p) => series(p).flatMap((c) => Array.from(c));
  const roi = Array.from({ length: C }, (_, c) => pooled(c).map(Math.exp));
  const shares = roi.map((r, c) => r.map((v) => (v * spendTotals[c]) / kpiTotal));
  const channels = roi.map((r, c) => {
    const logs = pooled(c);
    const mean = sum(logs) / logs.length;
    const q = quantiles(r);
    return {
      roi: q,
      contraction: short(1 - logs.reduce((a, v) => a + (v - mean) ** 2, 0) / logs.length / roiSd[c] ** 2),
      interval_ratio: short(q.q95 / q.q05),
      rhat: short(rhat(series(c))),
      ess_bulk: short(essBulk(series(c))),
      share_median: quantiles(shares[c]).q50,
    };
  });
  let maxRhat = 0;
  let minEss = Infinity;
  for (let p = 0; p < params; p++) {
    maxRhat = Math.max(maxRhat, rhat(series(p)));
    minEss = Math.min(minEss, essBulk(series(p)));
  }
  const run = {
    params,
    divergent: sum(chains.map((c) => c.divergent)),
    max_rhat: short(maxRhat),
    min_ess_bulk: short(minEss),
    baseline_share_median: quantiles(shares[0].map((_, d) => 1 - sum(shares.map((s) => s[d])))).q50,
  };
  return { run, channels, pooled };
}

function runTrial(e, trial) {
  const { sampler } = workerData.options;
  const C = trial.channels.length;
  const national = modelOf(e, { ...trial, kpi: trial.national_kpi, spend: trial.national_spend });
  const config = glue.defaultConfig(e, trial.weeks, trial.periods_per_year);
  const columns = config.nKnots + 2 * config.fourierOrder;
  const kpiTotal = sum(trial.national_kpi);
  const spendTotals = trial.national_spend.map(sum);
  const roiSd = Array(C).fill(glue.defaultPriors(e, "media").roiSd);

  const done = sample(e, national, sampler);
  const results = summarised(e, national, done.chains);
  const whole = measured(done.chains, done.params, C, kpiTotal, spendTotals, roiSd);
  whole.channels.forEach((c, i) => Object.assign(c, { engine_label: results.channels[i].reliability.label, engine_flags: results.channels[i].reliability.flags }));

  const channels = trial.spend.map((spend) => ({ variable: "media", effect: "roi", spend, media: spend, frequency: null }));
  const params = glue.build(e, { kpi: trial.kpi, population: trial.population, controls: [], channels, periodsPerYear: trial.periods_per_year });
  const chains = Array.from({ length: sampler.chains }, (_, c) => glue.chain(e, chainOptions(sampler, c)));
  const geo = measured(chains, params, C, kpiTotal, spendTotals, roiSd);
  // log_eta follows the national vector (MODEL.md "Parameter vector").
  geo.channels.forEach((c, i) => (c.eta = quantiles(geo.pooled(3 * C + columns + 1 + i).map(Math.exp))));
  const { name, kind, effect, geos, weeks, seed, population, inputs } = trial;
  return { name, kind, effect, geos, weeks, seed, population, channels: trial.channels, base_columns: columns, true: trial.true, inputs, national: { run: whole.run, channels: whole.channels }, geo: { run: geo.run, channels: geo.channels } };
}

// The trials kept in the result `name`, to add to, or a new result. One result holds the runs of
// one engine and one sampler, so a kept one of another is refused.
function keptOrNew(name, sampler) {
  const head = { measured: new Date().toISOString().slice(0, 10), engine_commit: engineCommit(), sampler: { ...sampler, seed: SEED } };
  if (!existsSync(resultFile(name))) return { ...head, runs: [] };
  const kept = readResult(name);
  for (const key of ["engine_commit", "sampler"]) {
    if (stringify(kept[key]) !== stringify(head[key])) {
      throw new Error(`bench/results/${name}.json was run with ${key} ${stringify(kept[key])}, not ${stringify(head[key])}: go on from that ${key}, or move the file away to start again`);
    }
  }
  return kept;
}

// One run a line, written beside and renamed, so that a stop leaves the last whole file.
function write(name, { runs, ...head }) {
  const lines = Object.entries(head).map(([key, value]) => ` ${stringify(key)}: ${stringify(value)},`);
  const file = resultFile(name);
  writeFileSync(`${file}.tmp`, `{\n${lines.join("\n")}\n "runs": [\n${runs.map((r) => stringify(r)).join(",\n")}\n ]\n}\n`);
  renameSync(`${file}.tmp`, file);
}

if (!isMainThread) answerJobs(runTrial);
else {
  checkDiagnostics();
  const defaultSampler = flag("--default-sampler");
  const sampler = defaultSampler ? DEFAULT_SAMPLER : SHORT_SAMPLER;
  // Another prior on eta is another engine, built from a copy of the tree.
  const etaSd = option("--eta-sd", null);
  const out = option("--out", null, String);
  // The noise partly common to the geos, as in every other run, or each geo's own.
  const noise = option("--noise", null, String);
  if (etaSd !== null && out === null) throw new Error("--eta-sd needs --out DIR, the directory its engine is written to");

  // The trials of another set of seeds are kept in a result of their own.
  const own = option("--name", null, String);
  let name = defaultSampler ? "geo_labels_default_sampler" : "geo_labels";
  if (noise !== null) name = `geo_labels_noise_${noise}`;
  if (etaSd !== null) name = `geo_labels_eta_${String(etaSd).replace(".", "_")}`;
  if (own !== null) name = own;
  const kept = keptOrNew(name, sampler);
  const have = new Set(kept.runs.map((r) => r.name));

  const trials = trialData("geo", "--first", option("--first-seed", 0), "--count", option("--seeds", 1), ...(noise === "own" ? ["--own-noise"] : []));
  const every = option("--every", 1);
  const compared = (t) => (etaSd === null && noise === null) || (t.geos === 10 && t.weeks === 104 && (noise === null || t.kind === "steady"));
  const wanted = trials.filter((t, i) => i % every === 0 && !have.has(t.name) && compared(t));
  console.log(`${wanted.length} trials to run, ${have.size} kept`);
  if (wanted.length > 0) {
    let wasm;
    if (etaSd !== null) {
      wasm = join(out, `${name}.wasm`);
      writeFileSync(wasm, buildEntryWith(replaced("model/geo_data.mbt", "ETA_SD : Double = 1.0", `ETA_SD : Double = ${etaSd}`), ENGINE));
    }
    const report = (progress, result) => {
      kept.runs.push(result);
      write(name, kept);
      console.log(`${progress} ${result.name}: geo rhat ${result.geo.run.max_rhat} ess ${result.geo.run.min_ess_bulk} div ${result.geo.run.divergent}`);
    };
    await runAll(new URL(import.meta.url), wanted, report, { sampler, wasm });
  }
}
