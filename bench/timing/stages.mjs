// Where the time of the reallocation and of the summary's diagnostics goes, at the size of plan.mjs.
//   node bench/timing/stages.mjs
import { readFileSync } from "node:fs";
import { performance } from "node:perf_hooks";
import { buildEntry } from "../lib/harness.mjs";
import { buildPackage } from "../lib/repo.mjs";
import { fingerprintOf, machine, moonVersion, writeResult } from "../lib/results.mjs";
import { median, round1, round3 } from "../lib/stats.mjs";
import { dataset, model } from "../lib/time_target.mjs";
import { SEED, pool, sample } from "../lib/trials.mjs";
import * as glue from "../../engine_worker/js/engine.mjs";
import { instantiate } from "../../engine_worker/js/host.mjs";
import { DEFAULT_MULTIPLIERS, DEFAULT_SAMPLER } from "../../npm/src/settings.ts";

const REPEATS = 3;
const STEPS = [1, 10, 100, 1000];

const e = await instantiate(readFileSync(buildPackage()));

const T = dataset.kpi.length;
const C = dataset.spend.length;

function measure(before, f) {
  const ms = [];
  let out;
  for (let i = 0; i < REPEATS; i++) {
    before();
    const start = performance.now();
    out = f();
    ms.push(performance.now() - start);
  }
  return { ms: ms.map(round1), ms_median: round1(median(ms)), fingerprint_sha256: fingerprintOf(out) };
}

const { chains } = sample(e, model);
const pooled = () => pool(e, model, chains);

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

console.log(`setup ${round1(setup)} ms, ${round3(perStep)} ms a step`);
writeResult("stages", {
  machine: machine(),
  runtime: `node ${process.version}`,
  moon: moonVersion(),
  dataset: { name: "weekly_10ch", periods: T, channels: C },
  sampler: { ...DEFAULT_SAMPLER, seed: SEED, draws_pooled: DEFAULT_SAMPLER.chains * DEFAULT_SAMPLER.draws },
  reallocation: { by_steps: reallocation, setup_ms: round1(setup), per_step_ms: round3(perStep) },
  summary,
  diagnostics: { parameters: C, chains: DEFAULT_SAMPLER.chains, draws: per, ...diagnostics },
});
