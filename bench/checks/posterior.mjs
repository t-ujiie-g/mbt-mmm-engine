// The sampler under its defaults against PyMC's posterior (posterior.json, posterior_channels.json),
// on the wasm-gc build; exits with 1 when a bound does not hold. CI runs it.
//   node bench/checks/posterior.mjs
import { DESCRIBED, MODELLED, WEEKS_PER_YEAR, buildEntry } from "../lib/harness.mjs";
import { DEFAULTS, POSTERIOR_SEED, measureSampler, readDescribedModelled, readModelled } from "../lib/sampler_measure.mjs";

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
