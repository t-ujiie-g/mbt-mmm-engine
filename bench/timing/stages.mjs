// Where the time of the reallocation and of the summary's diagnostics goes, at the size of plan.mjs.
//   node bench/timing/stages.mjs
import { readFileSync } from "node:fs";
import { performance } from "node:perf_hooks";
import { WEEKS_PER_YEAR, buildEntry, readDataset } from "../lib/harness.mjs";
import { buildPackage } from "../lib/repo.mjs";
import { fingerprint, machine, moonVersion, writeResult } from "../lib/results.mjs";
import { median, round3 } from "../lib/stats.mjs";
import { SEED, sample } from "../lib/trials.mjs";
import * as glue from "../../engine_worker/js/engine.mjs";
import { instantiate } from "../../engine_worker/js/host.mjs";
import { DEFAULT_MULTIPLIERS, DEFAULT_SAMPLER } from "../../npm/src/settings.ts";

const REPEATS = 3;
const STEPS = [1, 10, 100, 1000];

const e = await instantiate(readFileSync(buildPackage()));

const dataset = readDataset("weekly_10ch", {}, 1);
const T = dataset.kpi.length;
const C = dataset.spend.length;
const model = {
  kpi: dataset.kpi,
  controls: dataset.controls,
  channels: dataset.spend.map((spend) => ({ variable: "media", effect: "roi", spend, media: spend })),
  periodsPerYear: WEEKS_PER_YEAR,
};

const bits = (value) => fingerprint(JSON.stringify(value ?? null));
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

const { chains } = sample(e, model);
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

console.log(`setup ${round(setup)} ms, ${round3(perStep)} ms a step`);
writeResult("stages", {
  machine: machine(),
  runtime: `node ${process.version}`,
  moon: moonVersion(),
  dataset: { name: "weekly_10ch", periods: T, channels: C },
  sampler: { ...DEFAULT_SAMPLER, seed: SEED, draws_pooled: DEFAULT_SAMPLER.chains * DEFAULT_SAMPLER.draws },
  reallocation: { by_steps: reallocation, setup_ms: round(setup), per_step_ms: round3(perStep) },
  summary,
  diagnostics: { parameters: C, chains: DEFAULT_SAMPLER.chains, draws: per, ...diagnostics },
});
