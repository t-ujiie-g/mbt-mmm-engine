// Compares the sampler under its default settings with PyMC's posterior, on the wasm-gc build the
// product ships: the three modelled datasets (bench/golden/posterior.json) and the two whose
// channels are more than spend with an ROI (the coordinates the sampler draws, `unconstrained` in
// bench/golden/posterior_channels.json), under the bounds of docs/dev/COMMANDS.md "Goldens".
// Exits with 1 when one does not hold. It records no time and writes no file, so it also runs
// in CI.
//
//   node bench/posterior.mjs
import { DESCRIBED, MODELLED, WEEKS_PER_YEAR, buildEntry } from "./lib/harness.mjs";
import { DEFAULTS, POSTERIOR_SEED, measureSampler, readDescribedModelled, readModelled } from "./lib/sampler_measure.mjs";

const settings = [DEFAULTS];
const datasets = [
  ...MODELLED.map((name) => readModelled(name, settings, [POSTERIOR_SEED])),
  ...DESCRIBED.map((name) => readDescribedModelled(name, settings, [POSTERIOR_SEED])),
];
const measured = await measureSampler(buildEntry(), datasets, WEEKS_PER_YEAR);
const { bounds } = measured;
let failed = false;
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
      ` | divergent ${run.divergent}`,
  );
}
process.exit(failed ? 1 : 0);
