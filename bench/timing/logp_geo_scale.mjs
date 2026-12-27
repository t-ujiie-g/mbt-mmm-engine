// How the time of the national logp_and_grad grows with the length of the series: a dataset
// repeated G times, as long as the series of a geo model of G geos (MODEL.md "Geography").
//   node bench/timing/logp_geo_scale.mjs [--geos 1,10,47] [--browsers]
import { option } from "../lib/args.mjs";
import { WEEKS_PER_YEAR, buildEntry, hex, loadDataset, readDataset, run, timeCalls } from "../lib/harness.mjs";

const GEOS = option("--geos", [1, 10, 47], (text) => text.split(",").map(Number));

// The dataset repeated `geos` times. The year is stretched to `geos` whole years of 52 weeks so that
// the baseline keeps the national number of knots and seasonal pairs, which a geo model shares.
function repeated(dataset, geos) {
  const times = (series) => Array.from({ length: geos }, () => series).flat();
  return {
    name: `${dataset.name}_x${geos}`,
    repeats: geos,
    periods_per_year: geos === 1 ? WEEKS_PER_YEAR : Math.floor(WEEKS_PER_YEAR) * geos,
    kpi: times(dataset.kpi),
    spend: dataset.spend.map(times),
    controls: dataset.controls.map(times),
  };
}

async function measureScale(wasmBytes, datasets) {
  const { instance } = await WebAssembly.instantiate(wasmBytes, {});
  const e = instance.exports;
  const out = { datasets: {}, fingerprint: "" };
  for (const dataset of datasets) {
    const n = loadDataset(e, dataset, dataset.periods_per_year);
    if (n < 0) throw new Error(`${dataset.name} cannot be modelled`);
    for (let i = 0; i < n; i++) e.bench_set_theta(i, 0);
    out.fingerprint += hex(e.bench_logp(1));
    out.datasets[dataset.name] = {
      geos: dataset.repeats,
      periods: dataset.kpi.length,
      channels: dataset.spend.length,
      n_params: n,
      microseconds_per_call: timeCalls(e.bench_logp, Math.max(5, Math.round(500 / dataset.repeats)), 1000),
    };
  }
  return out;
}

// weekly_10ch has one control column, the promotion flag.
const national = [readDataset("weekly_3ch"), readDataset("weekly_10ch", {}, 1)];
await run({
  name: "logp_geo_scale",
  variants: { engine: buildEntry() },
  datasets: national.flatMap((dataset) => GEOS.map((geos) => repeated(dataset, geos))),
  measure: measureScale,
});
