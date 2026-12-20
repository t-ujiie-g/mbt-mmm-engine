// The sampler on geo models under the engine's defaults, for the time target of a geo run (VISION
// §2): per chain its time and gradients, per run its ess_bulk and ess_bulk per second of the
// slowest chain, which is the run's time with one worker per chain. Dev machine only, alone.
//   node bench/timing/sampler_geo.mjs [--datasets geo_small,geo_skewed,geo_47] [--browsers]
//   node bench/timing/sampler_geo.mjs --warmup W --draws D   (checks the script; writes nothing)
import { option } from "../lib/args.mjs";
import { WEEKS_PER_YEAR, buildEntry, readDescription, readGeoDataset, readGolden, run } from "../lib/harness.mjs";
import { DEFAULTS, POSTERIOR_SEED, measureSampler, setting } from "../lib/sampler_measure.mjs";

const names = option("--datasets", ["geo_small", "geo_skewed", "geo_47"], (text) => text.split(","));
const warmup = option("--warmup", null);
const draws = option("--draws", null);
const checking = warmup !== null || draws !== null;
const settings = [checking ? setting("draws", 0.99, warmup ?? 1000, draws ?? 2000) : DEFAULTS];
// geo_47 is only timed: the description of its channels is the file make_fixtures.py --geo writes
// beside its CSVs.
const describe = (name) => readGolden("geo.json")[name] ?? readDescription(name);
const datasets = names.map((name) => readGeoDataset(name, describe(name), { posterior: null, settings, seeds: [POSTERIOR_SEED] }));
if (checking) {
  const measured = await measureSampler(buildEntry(), datasets, WEEKS_PER_YEAR);
  for (const [name, d] of Object.entries(measured.datasets)) {
    const r = d.settings[settings[0].name].runs[0];
    console.log(name, d.n_params, { gradients_chains: r.gradients_chains, mean_tree_depth: r.mean_tree_depth, min_ess_bulk: r.min_ess_bulk, divergent: r.divergent });
  }
} else {
  await run({ name: "sampler_geo", variants: { engine: buildEntry() }, datasets, measure: measureSampler });
}
