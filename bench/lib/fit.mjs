// One full run of a trial-shaped dataset for scripts in Python (bench/next_move.py): reads
// { kpi, spend: [series per channel], periods_per_year, count } as JSON on stdin, builds its model
// as the application does (bench/lib/trials.mjs `modelOf`) with the baseline the measurement was
// made with (`fixtureConfig`), runs the default sampler with seed SEED
// and writes { params, draws } to stdout: the unconstrained draws of every chain, chain after
// chain, each a list of `params` numbers. Needs npm/dist/engine.wasm (`npm run build` in npm/).
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { fixtureConfig, root } from "./harness.mjs";
import { SEED, modelOf } from "./trials.mjs";
import * as glue from "../../engine_worker/js/engine.mjs";
import { instantiate } from "../../engine_worker/js/host.mjs";
import { DEFAULT_SAMPLER } from "../../npm/src/settings.ts";

const trial = JSON.parse(readFileSync(0, "utf8"));
const e = await instantiate(readFileSync(join(root, "npm/dist/engine.wasm")));
const params = glue.build(e, modelOf(e, trial, fixtureConfig(trial.kpi.length, trial.periods_per_year)));
const draws = [];
for (let c = 0; c < DEFAULT_SAMPLER.chains; c++) {
  const run = glue.chain(e, { seed: SEED, chain: c, warmup: DEFAULT_SAMPLER.warmup, draws: DEFAULT_SAMPLER.draws, targetAccept: DEFAULT_SAMPLER.targetAccept });
  for (let d = 0; d < DEFAULT_SAMPLER.draws; d++) draws.push(Array.from(run.draws.slice(d * params, (d + 1) * params)));
}
process.stdout.write(JSON.stringify({ params, draws }));
