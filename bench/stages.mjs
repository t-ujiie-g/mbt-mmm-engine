// Where the time of the reallocation and of the summary's diagnostics goes, at the size of the
// time target of VISION §2: weekly_10ch sampled under the engine's defaults (4 chains of
// 1,000 + 2,000 transitions, seed 1, 8,000 draws), then the reallocation over the pooled draws
// at 1, 10, 100 and 1,000 steps (the default), so that the time of setting up (constraining the
// draws, the adstock of each channel, the summaries) separates from the time of a step; and,
// through the bench entry, rhat and ess_bulk of 10 parameters of 4 chains of 2,000 draws, what
// the summary computes for the labels. 3 calls each; the median, and a fingerprint of the
// reallocation's bits. Writes bench/results/stages.json.
//
//   node bench/stages.mjs        (from the repository root; builds npm/ first)
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { cpus } from "node:os";
import { join } from "node:path";
import { performance } from "node:perf_hooks";
import { buildEntry, readDataset, root } from "./lib/harness.mjs";
import * as glue from "../engine_worker/js/engine.mjs";
import { instantiate } from "../engine_worker/js/host.mjs";
import { DEFAULT_MULTIPLIERS, DEFAULT_SAMPLER } from "../npm/src/settings.ts";

const SEED = 1;
const REPEATS = 3;
const STEPS = [1, 10, 100, 1000];

execFileSync("npm", ["run", "build"], { cwd: join(root, "npm"), stdio: "inherit" });
const e = await instantiate(readFileSync(join(root, "npm/dist/engine.wasm")));

const dataset = readDataset("weekly_10ch", {}, 1);
const T = dataset.kpi.length;
const C = dataset.spend.length;
const model = {
  kpi: dataset.kpi,
  controls: dataset.controls,
  channels: dataset.spend.map((spend) => ({ variable: "media", effect: "roi", spend, media: spend })),
  periodsPerYear: 365.25 / 7,
};

const bits = (value) => createHash("sha256").update(JSON.stringify(value ?? null)).digest("hex").slice(0, 16);
const median = (xs) => [...xs].sort((a, b) => a - b)[Math.floor(xs.length / 2)];
const round = (x) => Math.round(x * 10) / 10;

function measure(before, f) {
  const ms = [];
  let out;
  for (let i = 0; i < REPEATS; i++) {
    before();
    const start = performance.now();
    out = f();
    ms.push(performance.now() - start);
  }
  return { ms: ms.map(round), ms_median: round(median(ms)), fingerprint_sha256: bits(out) };
}

glue.build(e, model);
const chains = [];
for (let c = 0; c < DEFAULT_SAMPLER.chains; c++) {
  chains.push(glue.chain(e, { seed: SEED, chain: c, warmup: DEFAULT_SAMPLER.warmup, draws: DEFAULT_SAMPLER.draws, targetAccept: DEFAULT_SAMPLER.targetAccept }));
  console.log(`chain ${c} sampled`);
}
const pooled = () => {
  glue.build(e, model);
  glue.pool(e, chains);
};

const reallocation = {};
for (const steps of STEPS) {
  reallocation[steps] = measure(pooled, () => glue.reallocate(e, C, { steps }));
  console.log(`reallocation, ${steps} steps: ${reallocation[steps].ms.join(", ")} ms`);
}
const [first, last] = [STEPS[0], STEPS[STEPS.length - 1]];
const perStep = (reallocation[last].ms_median - reallocation[first].ms_median) / (last - first);
const setup = reallocation[first].ms_median - perStep * first;

const summary = measure(() => glue.build(e, model), () => glue.summarise(e, chains, [...DEFAULT_MULTIPLIERS], T, C));
console.log(`summary: ${summary.ms.join(", ")} ms`);

const { instance } = await WebAssembly.instantiate(buildEntry(), { Math });
const per = DEFAULT_SAMPLER.draws;
const diagnostics = measure(() => {}, () => instance.exports.bench_diagnostics(C, DEFAULT_SAMPLER.chains, per, SEED));
console.log(`diagnostics of ${C} parameters: ${diagnostics.ms.join(", ")} ms`);

const git = (...args) => execFileSync("git", args, { cwd: root, encoding: "utf8" }).trim();
const results = {
  measured: new Date().toISOString().slice(0, 10),
  engine_commit: git("rev-parse", "--short", "HEAD") + (git("status", "--porcelain", "--", ".", ":!bench/results") ? " with uncommitted changes" : ""),
  machine: `${cpus()[0].model}, ${process.platform} ${process.arch}`,
  runtime: `node ${process.version}`,
  moon: execFileSync("moon", ["version"], { encoding: "utf8" }).trim(),
  dataset: { name: "weekly_10ch", periods: T, channels: C },
  sampler: { ...DEFAULT_SAMPLER, seed: SEED, draws_pooled: DEFAULT_SAMPLER.chains * DEFAULT_SAMPLER.draws },
  reallocation: { by_steps: reallocation, setup_ms: round(setup), per_step_ms: Math.round(perStep * 1000) / 1000 },
  summary,
  diagnostics: { parameters: C, chains: DEFAULT_SAMPLER.chains, draws: per, ...diagnostics },
};
writeFileSync(join(root, "bench/results/stages.json"), JSON.stringify(results, null, 1) + "\n");
console.log(`setup ${results.reallocation.setup_ms} ms, ${results.reallocation.per_step_ms} ms a step`);
console.log("bench/results/stages.json");
