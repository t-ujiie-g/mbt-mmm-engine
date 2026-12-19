// The time of the quick estimate on the modelled datasets, and its distance from quick.json.
//   node bench/timing/quick.mjs [--browsers]
import { MODELLED, buildEntry, hex, loadDataset, readDataset, readGolden, run } from "../lib/harness.mjs";

async function measureQuick(wasmBytes, datasets, weeksPerYear) {
  const { instance } = await WebAssembly.instantiate(wasmBytes, {});
  const e = instance.exports;
  const out = { datasets: {}, fingerprint: "" };
  for (const dataset of datasets) {
    const n = loadDataset(e, dataset, weeksPerYear);
    const logp = e.bench_quick(1);
    out.fingerprint += hex(logp);
    let maxThetaError = 0;
    for (let i = 0; i < n; i++) {
      const value = e.bench_quick_theta(i);
      out.fingerprint += hex(value);
      maxThetaError = Math.max(maxThetaError, Math.abs(value - dataset.quick.theta[i]));
    }
    const calls = 20;
    e.bench_quick(calls);
    const samples = [];
    for (let i = 0; i < 31; i++) {
      const start = performance.now();
      e.bench_quick(calls);
      samples.push((performance.now() - start) / calls);
    }
    samples.sort((a, b) => a - b);
    out.datasets[dataset.name] = {
      n_params: n,
      evaluations: e.bench_quick_evaluations(),
      logp_error: Math.abs(logp - dataset.quick.logp),
      max_theta_error: maxThetaError,
      milliseconds: { median: samples[15], min: samples[0], max: samples[30] },
    };
  }
  return out;
}

const golden = readGolden("quick.json");
await run({
  name: "quick",
  variants: { engine: buildEntry() },
  datasets: MODELLED.map((name) => readDataset(name, { quick: golden[name] })),
  measure: measureQuick,
});
