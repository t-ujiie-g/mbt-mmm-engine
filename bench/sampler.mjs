// Measures the sampler (docs/dev/MODEL.md "Sampler") on the three modelled datasets under the
// settings its defaults were chosen among: what the scale is estimated from, the target
// acceptance and the length of the warm-up. For every setting and seed it runs the chains one
// after the other and records the time of each, the gradients taken, the divergent transitions,
// `rhat`, `ess_bulk`, the distance from PyMC's posterior (bench/golden/posterior.json) with
// whether its bounds hold (docs/dev/COMMANDS.md), and a checksum of the bits of the draws.
//
//   node bench/sampler.mjs              the settings x 8 seeds, in Node: bench/results/sampler.json
//   node bench/sampler.mjs --large      the size of the time target of VISION §2: weekly_10ch
//                                       and weekly_10ch_mixed (the same size with channels of
//                                       every kind, MODEL.md "Channels") under four settings x
//                                       3 seeds: bench/results/sampler_large.json
//   node bench/sampler.mjs --channels   weekly_mixed and weekly_count against
//                                       bench/golden/posterior_channels.json under five settings
//                                       x 8 seeds: bench/results/sampler_channels.json
//   node bench/sampler.mjs --browsers   three settings x 1 seed, and weekly_10ch under the
//                                       settings of the engine's default, in Node and in every
//                                       browser that opens the page:
//                                       bench/results/sampler_browsers.json
//
// weekly_10ch and weekly_10ch_mixed have no posterior from PyMC, so their runs carry no distance
// from one.
//
// The chains of a run are timed one by one in one thread. In the product each chain has a worker,
// so the wall time of a run is about its slowest chain (`ms_slowest`) on a machine with a core
// per chain; `ms_total` is the time on one core. Run alone on the dev machine (AGENTS.md §5).
import { DESCRIBED, MODELLED, buildEntry, readDataset, readDescribed, readDescription, run } from "./lib/harness.mjs";
import { POSTERIOR_SEED, measureSampler, readDescribedModelled, readModelled, setting } from "./lib/sampler_measure.mjs";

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
