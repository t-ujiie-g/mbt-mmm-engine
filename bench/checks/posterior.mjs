// The sampler under its defaults against PyMC's posterior (posterior.json, posterior_channels.json,
// posterior_geo.json), on the wasm-gc build; exits with 1 when a bound does not hold. CI runs it
// on its default datasets; --datasets names others (geo_skewed, which takes too long for CI), and
// --out writes what does not depend on the machine to bench/results/<out>.json.
//   node bench/checks/posterior.mjs [--datasets geo_skewed] [--out posterior_geo_skewed]
import { option } from "../lib/args.mjs";
import { DESCRIBED, MODELLED, WEEKS_PER_YEAR, buildEntry } from "../lib/harness.mjs";
import { writeResult } from "../lib/results.mjs";
import {
  DEFAULTS,
  GEO_MODELLED,
  POSTERIOR_SEED,
  measureSampler,
  readDescribedModelled,
  readGeoModelled,
  readModelled,
} from "../lib/sampler_measure.mjs";

const settings = [DEFAULTS];
const CI = [...MODELLED, ...DESCRIBED, "geo_small"];
const names = option("--datasets", CI, (text) => text.split(","));
const out = option("--out", null, String);
const read = (name) => {
  const reader = MODELLED.includes(name)
    ? readModelled
    : DESCRIBED.includes(name)
      ? readDescribedModelled
      : GEO_MODELLED.includes(name)
        ? readGeoModelled
        : null;
  if (!reader) throw new Error(`no posterior of ${name}`);
  return reader(name, settings, [POSTERIOR_SEED]);
};
const measured = await measureSampler(buildEntry(), names.map(read), WEEKS_PER_YEAR);
const { bounds } = measured;
let failed = false;
const kept = {};
for (const [name, dataset] of Object.entries(measured.datasets)) {
  const run = dataset.settings[settings[0].name].runs[0];
  failed ||= !run.within_bounds;
  console.log(
    `${name}: ${run.within_bounds ? "within bounds" : "OUT OF BOUNDS"}` +
      ` | mean ${run.mean_error_sd.toFixed(3)} sd (<= ${bounds.meanError})` +
      ` | sd ratio ${run.sd_ratio.map((v) => v.toFixed(3)).join(" to ")} (${bounds.sdRatio.join(" to ")})` +
      ` | quantiles ${run.quantile_error_sd.toFixed(3)} sd (<= ${bounds.quantileError})` +
      ` | rhat ${run.max_rhat.toFixed(4)} (< ${bounds.maxRhat})` +
      ` | ess_bulk ${run.min_ess_bulk.toFixed(0)} (> ${bounds.minEss})` +
      ` | divergent ${run.divergent}` +
      ` | tree depth ${run.mean_tree_depth.toFixed(2)} (max ${run.max_tree_depth})` +
      ` | gradients/draw ${run.gradients_per_draw.toFixed(1)}` +
      ` | worst coordinates ${JSON.stringify(run.worst_coordinates)}`,
  );
  // Times are left out: they depend on the machine (AGENTS.md §5).
  const { ms_chains, ms_slowest, ms_total, ess_per_second_slowest, ess_per_second_total, ...rest } = run;
  kept[name] = { n_params: dataset.n_params, ...rest };
}
if (out) writeResult(out, { settings: "engine defaults", seed: POSTERIOR_SEED, bounds, datasets: kept });
process.exit(failed ? 1 : 0);
