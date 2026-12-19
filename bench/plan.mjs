// What follows a run, at the size of the time target of VISION §2: weekly_10ch (156 weeks, 10
// channels, one control) sampled under the engine's defaults (4 chains of 1,000 + 2,000
// transitions, seed 1, 8,000 draws), then the summary with its response curves, the default
// reallocation, a forecast of 13 weeks and the fit, through the exports the workers call (the
// engine wasm of npm/dist, in Node). For each: the time of 3 calls, the JavaScript heap it leaves
// allocated before a collection (wasm-gc objects live there; rough) and after one, and a
// fingerprint of its bits. The chains run one after the other in one thread; their times are
// recorded too. Writes bench/results/plan.json.
//
//   node --expose-gc bench/plan.mjs        (from the repository root; builds npm/ first)
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { cpus } from "node:os";
import { join } from "node:path";
import { performance } from "node:perf_hooks";
import { readDataset, root } from "./lib/harness.mjs";
import * as glue from "../engine_worker/js/engine.mjs";
import { instantiate } from "../engine_worker/js/host.mjs";
import { DEFAULT_MULTIPLIERS, DEFAULT_SAMPLER } from "../npm/src/settings.ts";

if (typeof globalThis.gc !== "function") throw new Error("run with node --expose-gc");
const SEED = 1;
const HORIZON = 13;
const REPEATS = 3;

execFileSync("npm", ["run", "build"], { cwd: join(root, "npm"), stdio: "inherit" });
const wasm = readFileSync(join(root, "npm/dist/engine.wasm"));
const e = await instantiate(wasm);

const dataset = readDataset("weekly_10ch", {}, 1);
const T = dataset.kpi.length;
const C = dataset.spend.length;
const K = dataset.controls.length;
const model = {
  kpi: dataset.kpi,
  controls: dataset.controls,
  channels: dataset.spend.map((spend) => ({ variable: "media", effect: "roi", spend, media: spend })),
  periodsPerYear: 365.25 / 7,
};

const bits = (value) => createHash("sha256").update(JSON.stringify(value ?? null)).digest("hex").slice(0, 16);
const mb = (bytes) => Math.round(bytes / 1e5) / 10;
const median = (xs) => [...xs].sort((a, b) => a - b)[Math.floor(xs.length / 2)];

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
  return { ms: ms.map((x) => Math.round(x * 10) / 10), ms_median: Math.round(median(ms) * 10) / 10, ...heap, fingerprint_sha256: bits(out) };
}

glue.build(e, model);
const chains = [];
const chainMs = [];
for (let c = 0; c < DEFAULT_SAMPLER.chains; c++) {
  const start = performance.now();
  chains.push(glue.chain(e, { seed: SEED, chain: c, warmup: DEFAULT_SAMPLER.warmup, draws: DEFAULT_SAMPLER.draws, targetAccept: DEFAULT_SAMPLER.targetAccept }));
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

const git = (...args) => execFileSync("git", args, { cwd: root, encoding: "utf8" }).trim();
const results = {
  measured: new Date().toISOString().slice(0, 10),
  engine_commit: git("rev-parse", "--short", "HEAD") + (git("status", "--porcelain", "--", ".", ":!bench/results") ? " with uncommitted changes" : ""),
  machine: `${cpus()[0].model}, ${process.platform} ${process.arch}`,
  runtime: `node ${process.version}`,
  moon: execFileSync("moon", ["version"], { encoding: "utf8" }).trim(),
  dataset: { name: "weekly_10ch", periods: T, channels: C, controls: K },
  sampler: { ...DEFAULT_SAMPLER, seed: SEED, draws_pooled: DEFAULT_SAMPLER.chains * DEFAULT_SAMPLER.draws },
  chains: { ms: chainMs, ms_slowest: Math.max(...chainMs), divergent: chains.map((c) => c.divergent), fingerprint_sha256: bits(chains.map((c) => Array.from(c.draws))) },
  wasm_memory_mb: mb(e.memory.buffer.byteLength),
  multipliers: multipliers.length,
  horizon: HORIZON,
  steps,
};
writeFileSync(join(root, "bench/results/plan.json"), JSON.stringify(results, null, 1) + "\n");
console.log("bench/results/plan.json");
