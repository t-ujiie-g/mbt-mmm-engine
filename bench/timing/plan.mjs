// What follows a run at the size of the time target: pooling, the summary, the reallocation, a
// forecast and the fit, through the exports the workers call.
//   node --expose-gc bench/timing/plan.mjs
import { readFileSync } from "node:fs";
import { performance } from "node:perf_hooks";
import { WEEKS_PER_YEAR, readDataset } from "../lib/harness.mjs";
import { buildPackage } from "../lib/repo.mjs";
import { fingerprint, machine, moonVersion, writeResult } from "../lib/results.mjs";
import { median } from "../lib/stats.mjs";
import { SEED, chainOptions } from "../lib/trials.mjs";
import * as glue from "../../engine_worker/js/engine.mjs";
import { instantiate } from "../../engine_worker/js/host.mjs";
import { DEFAULT_MULTIPLIERS, DEFAULT_SAMPLER } from "../../npm/src/settings.ts";

if (typeof globalThis.gc !== "function") throw new Error("run with node --expose-gc");
const HORIZON = 13;
const REPEATS = 3;

const e = await instantiate(readFileSync(buildPackage()));

const dataset = readDataset("weekly_10ch", {}, 1);
const T = dataset.kpi.length;
const C = dataset.spend.length;
const K = dataset.controls.length;
const model = {
  kpi: dataset.kpi,
  controls: dataset.controls,
  channels: dataset.spend.map((spend) => ({ variable: "media", effect: "roi", spend, media: spend })),
  periodsPerYear: WEEKS_PER_YEAR,
};

const bits = (value) => fingerprint(JSON.stringify(value ?? null));
const mb = (bytes) => Math.round(bytes / 1e5) / 10;
const round = (x) => Math.round(x * 10) / 10;

// Times `f` REPEATS times after `before` (not timed); the heap after the last call, before and
// after a collection, against the heap after a collection before it.
function measure(before, f) {
  const ms = [];
  let out;
  let heap;
  for (let i = 0; i < REPEATS; i++) {
    before();
    globalThis.gc();
    const base = process.memoryUsage().heapUsed;
    const start = performance.now();
    out = f();
    ms.push(performance.now() - start);
    const left = process.memoryUsage().heapUsed;
    globalThis.gc();
    heap = { allocated_mb: mb(left - base), retained_mb: mb(process.memoryUsage().heapUsed - base) };
  }
  return { ms: ms.map(round), ms_median: round(median(ms)), ...heap, fingerprint_sha256: bits(out) };
}

// The chains one by one, each timed.
glue.build(e, model);
const chains = [];
const chainMs = [];
for (let c = 0; c < DEFAULT_SAMPLER.chains; c++) {
  const start = performance.now();
  chains.push(glue.chain(e, chainOptions(DEFAULT_SAMPLER, c)));
  chainMs.push(Math.round(performance.now() - start));
  console.log(`chain ${c}: ${chainMs[c]} ms, ${chains[c].divergent} divergent`);
}

// A fresh model, then every chain pooled: what the worker does before a summary or a plan.
const pooled = () => {
  glue.build(e, model);
  glue.pool(e, chains);
};
const multipliers = [...DEFAULT_MULTIPLIERS];
const recent = (series) => {
  const tail = series.slice(-HORIZON);
  return tail.reduce((a, b) => a + b, 0) / tail.length;
};
const plan = { horizon: HORIZON, controls: dataset.controls.map(() => null), media: dataset.spend.map((s) => new Array(HORIZON).fill(recent(s))) };

const steps = {
  pool: measure(() => glue.build(e, model), () => glue.pool(e, chains)),
  summary: measure(() => glue.build(e, model), () => glue.summarise(e, chains, multipliers, T, C)),
  reallocation: measure(pooled, () => glue.reallocate(e, C)),
  forecast: measure(pooled, () => glue.forecast(e, K, C, plan)),
  fit: measure(pooled, () => glue.fit(e, T)),
};
for (const [name, m] of Object.entries(steps)) console.log(`${name}: ${m.ms.join(", ")} ms; heap ${m.allocated_mb} MB allocated, ${m.retained_mb} MB retained`);

writeResult("plan", {
  machine: machine(),
  runtime: `node ${process.version}`,
  moon: moonVersion(),
  dataset: { name: "weekly_10ch", periods: T, channels: C, controls: K },
  sampler: { ...DEFAULT_SAMPLER, seed: SEED, draws_pooled: DEFAULT_SAMPLER.chains * DEFAULT_SAMPLER.draws },
  chains: { ms: chainMs, ms_slowest: Math.max(...chainMs), divergent: chains.map((c) => c.divergent), fingerprint_sha256: bits(chains.map((c) => Array.from(c.draws))) },
  wasm_memory_mb: mb(e.memory.buffer.byteLength),
  multipliers: multipliers.length,
  horizon: HORIZON,
  steps,
});
