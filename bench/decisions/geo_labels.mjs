// Rules of the reliability labels of a geo model, on geo trials whose national ROIs are known
// (geo_trials.py), each also run summed to the country. Every trial is kept as it ends, so a
// stopped run goes on where it was; the tables are made by geo_labels_report.mjs.
//   node bench/decisions/geo_labels.mjs --seeds N [--first-seed F] [--default-sampler] [--every K]
//   node bench/decisions/geo_labels.mjs --seeds N --eta-sd X --out DIR   (10 geos, 104 weeks, eta ~ HalfNormal(X))
//   node bench/decisions/geo_labels.mjs --seeds N --noise shared|own   (steady, 10 geos, 104 weeks)
import { existsSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { isMainThread, workerData } from "node:worker_threads";
import { flag, option } from "../lib/args.mjs";
import { checkDiagnostics, essBulk, rhat } from "../lib/diagnostics.mjs";
import { buildEntryWith, replaced } from "../lib/harness.mjs";
import { engineCommit } from "../lib/results.mjs";
import { root } from "../lib/repo.mjs";
import { quantile, sum } from "../lib/stats.mjs";
import { SEED, answerJobs, chainOptions, modelOf, runAll, sample, summarised, trialData } from "../lib/trials.mjs";
import * as glue from "../../engine_worker/js/engine.mjs";
import { DEFAULT_SAMPLER } from "../../npm/src/settings.ts";

// Half the default warm-up and draws; --default-sampler checks on some trials that the labels hold.
const SHORT_SAMPLER = { ...DEFAULT_SAMPLER, warmup: 500, draws: 1000 };
const ENGINE = "_build/wasm-gc/release/build/engine_worker/engine_worker.wasm";
const short = (x) => Number(x.toPrecision(5));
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
  const columns = config.n_knots + 2 * config.fourier_order;
  const kpiTotal = sum(trial.national_kpi);
  const spendTotals = trial.national_spend.map(sum);
  const roiSd = Array(C).fill(glue.defaultPriors(e, "media").roi_sd);

  const done = sample(e, national, sampler);
  const results = summarised(e, national, done.chains);
  const whole = measured(done.chains, done.params, C, kpiTotal, spendTotals, roiSd);
  whole.channels.forEach((c, i) => Object.assign(c, { engine_label: results.channels[i].reliability.label, engine_flags: results.channels[i].reliability.flags }));

  const channels = trial.spend.map((spend) => ({ variable: "media", effect: "roi", spend, media: spend, frequency: null }));
  const params = glue.buildGeo(e, { kpi: trial.kpi, population: trial.population, controls: [], channels, periodsPerYear: trial.periods_per_year });
  const chains = Array.from({ length: sampler.chains }, (_, c) => glue.chain(e, chainOptions(sampler, c)));
  const geo = measured(chains, params, C, kpiTotal, spendTotals, roiSd);
  // log_eta follows the national vector (MODEL.md "Parameter vector").
  geo.channels.forEach((c, i) => (c.eta = quantiles(geo.pooled(3 * C + columns + 1 + i).map(Math.exp))));
  const { name, kind, effect, geos, weeks, seed, population, inputs } = trial;
  return { name, kind, effect, geos, weeks, seed, population, channels: trial.channels, base_columns: columns, true: trial.true, inputs, national: { run: whole.run, channels: whole.channels }, geo: { run: geo.run, channels: geo.channels } };
}

if (!isMainThread) answerJobs(runTrial);
else {
  checkDiagnostics();
  const sampler = flag("--default-sampler") ? DEFAULT_SAMPLER : SHORT_SAMPLER;
  // Another prior on eta is another engine, built from a copy of the tree.
  const etaSd = option("--eta-sd", null);
  const etaName = `geo_labels_eta_${String(etaSd).replace(".", "_")}`;
  // The noise partly common to the geos, as in every other run, or each geo's own.
  const noise = option("--noise", null, String);
  let wasm;
  if (etaSd !== null) {
    wasm = join(option("--out", null, String), `${etaName}.wasm`);
    writeFileSync(wasm, buildEntryWith(replaced("model/geo_data.mbt", "ETA_SD : Double = 1.0", `ETA_SD : Double = ${etaSd}`), ENGINE));
  }
  const file = join(root, "bench/results", `${etaSd !== null ? etaName : noise !== null ? `geo_labels_noise_${noise}` : flag("--default-sampler") ? "geo_labels_default_sampler" : "geo_labels"}.json`);
  const kept = existsSync(file) ? JSON.parse(readFileSync(file, "utf8")) : { measured: new Date().toISOString().slice(0, 10), engine_commit: engineCommit(), sampler: { ...sampler, seed: SEED }, runs: [] };
  const have = new Set(kept.runs.map((r) => r.name));
  const wanted = trialData("geo", "--first", option("--first-seed", 0), "--count", option("--seeds", 1), ...(noise === "own" ? ["--own-noise"] : [])).filter((t, i) => i % option("--every", 1) === 0 && !have.has(t.name) && ((etaSd === null && noise === null) || (t.geos === 10 && t.weeks === 104)) && (noise === null || t.kind === "steady"));
  console.log(`${wanted.length} trials to run, ${have.size} kept`);
  if (wanted.length > 0) {
    await runAll(
      new URL(import.meta.url),
      wanted,
      (progress, result) => {
        kept.runs.push(result);
        // Written beside and renamed, so that a stop leaves the last whole file.
        writeFileSync(`${file}.tmp`, `{\n${Object.entries(kept).filter(([k]) => k !== "runs").map(([k, v]) => ` ${JSON.stringify(k)}: ${JSON.stringify(v)},`).join("\n")}\n "runs": [\n${kept.runs.map((r) => JSON.stringify(r)).join(",\n")}\n ]\n}\n`);
        renameSync(`${file}.tmp`, file);
        console.log(`${progress} ${result.name}: geo rhat ${result.geo.run.max_rhat} ess ${result.geo.run.min_ess_bulk} div ${result.geo.run.divergent}`);
      },
      { sampler, wasm },
    );
  }
}
