// One run of a geo model for geo_next_move.py: reads { kpi, spend, population, periods_per_year, periods,
// draws } as JSON on stdin and writes the width of log ROI of each channel over the first `periods`
// and, when asked, every draw.
//   node bench/decisions/geo_next_move_fit.mjs < trial.json   (needs npm/dist/engine.wasm)
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { root } from "../lib/repo.mjs";
import { modelOf, pool, sample } from "../lib/trials.mjs";
import * as glue from "../../engine_worker/js/engine.mjs";
import { instantiate } from "../../engine_worker/js/host.mjs";
import { DEFAULT_SAMPLER } from "../../npm/src/settings.ts";

const trial = JSON.parse(readFileSync(0, "utf8"));
const e = await instantiate(readFileSync(join(root, "npm/dist/engine.wasm")));
const T = trial.kpi[0].length;
const config = glue.defaultConfig(e, T, trial.periods_per_year);
const model = { ...modelOf(e, trial, config), population: trial.population };
// Half the default warm-up and draws, as geo_labels.mjs.
const { params, chains } = sample(e, model, { ...DEFAULT_SAMPLER, warmup: 500, draws: 1000 });
pool(e, model, chains);
const [{ channels }] = glue.spans(e, trial.spend.length, [{ first: 0, periods: trial.periods }]);
const widths = channels.map(({ contribution: { q05, q95 } }) => Math.log(q95 / q05));
const draws = trial.draws ? chains.flatMap(({ draws }) => Array.from({ length: draws.length / params }, (_, d) => Array.from(draws.slice(d * params, (d + 1) * params)))) : null;
process.stdout.write(JSON.stringify({ config, widths, draws }));
