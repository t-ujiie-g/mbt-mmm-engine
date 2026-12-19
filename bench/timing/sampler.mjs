// The sampler on the modelled datasets under the settings its defaults were chosen among.
//   node bench/timing/sampler.mjs [--large | --channels | --browsers]
import { DESCRIBED, MODELLED, buildEntry, readDataset, readDescribed, readDescription, run } from "../lib/harness.mjs";
import { POSTERIOR_SEED, measureSampler, readDescribedModelled, readModelled, setting } from "../lib/sampler_measure.mjs";

const SEEDS = [POSTERIOR_SEED, 1, 2, 3, 4, 5, 6, 7];

const FULL = [
  ...["draws", "draws_and_gradients"].flatMap((from) => [0.9, 0.95, 0.99].map((t) => setting(from, t, 1000))),
  ...[0.95, 0.99].flatMap((t) => [500, 1500].map((w) => setting("draws", t, w))),
];
// The engine's default settings (MODEL.md "Sampler") written out, so that a result states them.
const AS_DEFAULT = setting("draws", 0.99, 1000, 2000);
const LARGE = [setting("draws", 0.95, 1000), setting("draws", 0.99, 1000), setting("draws", 0.99, 500), AS_DEFAULT];
const CHANNELS = [
  ...[500, 1000, 1500].map((w) => setting("draws", 0.99, w)),
  AS_DEFAULT,
  setting("draws_and_gradients", 0.99, 1000),
];
const SHORT = [setting("draws", 0.95, 1000), setting("draws", 0.99, 1000), setting("draws_and_gradients", 0.95, 1000)];

const browsers = process.argv.includes("--browsers");
const large = process.argv.includes("--large");
const channels = process.argv.includes("--channels");
const modelled = (settings, seeds) => MODELLED.map((name) => readModelled(name, settings, seeds));
// weekly_10ch has one control column, the promotion flag.
const weekly10 = (settings, seeds) => readDataset("weekly_10ch", { posterior: null, settings, seeds }, 1);
// The description of its channels is the file make_fixtures.py --timed writes beside its CSV.
const weekly10Mixed = (settings, seeds) =>
  readDescribed("weekly_10ch_mixed", readDescription("weekly_10ch_mixed"), { posterior: null, settings, seeds });
await run({
  name: browsers ? "sampler_browsers" : large ? "sampler_large" : channels ? "sampler_channels" : "sampler",
  variants: { engine: buildEntry() },
  datasets: browsers
    ? [...modelled(SHORT, SEEDS.slice(0, 1)), weekly10([AS_DEFAULT], SEEDS.slice(0, 1))]
    : large
      ? [weekly10(LARGE, SEEDS.slice(0, 3)), weekly10Mixed(LARGE, SEEDS.slice(0, 3))]
      : channels
        ? DESCRIBED.map((name) => readDescribedModelled(name, CHANNELS, SEEDS))
        : modelled(FULL, SEEDS),
  measure: measureSampler,
});
