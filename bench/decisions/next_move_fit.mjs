// One full run for next_move_methods.py: reads { kpi, spend, periods_per_year, count } as JSON on
// stdin and writes { params, draws }, every chain's unconstrained draws one after the other.
//   node bench/decisions/next_move_fit.mjs < trial.json   (needs npm/dist/engine.wasm)
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { fixtureConfig, root } from "../lib/harness.mjs";
import { modelOf, sample } from "../lib/trials.mjs";
import { instantiate } from "../../engine_worker/js/host.mjs";

const trial = JSON.parse(readFileSync(0, "utf8"));
const e = await instantiate(readFileSync(join(root, "npm/dist/engine.wasm")));
const { params, chains } = sample(e, modelOf(e, trial, fixtureConfig(trial.kpi.length, trial.periods_per_year)));
const draws = chains.flatMap((run) => Array.from({ length: run.draws.length / params }, (_, d) => Array.from(run.draws.slice(d * params, (d + 1) * params))));
process.stdout.write(JSON.stringify({ params, draws }));
