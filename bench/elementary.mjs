// Measures the two ways of computing exp, log, sin and cos (docs/dev/TOOLCHAIN.md "Elementary
// functions"): MoonBit's own code, and the host's Math imported into the wasm. For each it
// records the size of the bench entry, its imports, the time of one logp_and_grad on the
// synthetic datasets, and a fingerprint of the bits it returns.
//
//   node bench/elementary.mjs [--browsers]
//
// Writes bench/results/elementary.json. Run alone on the dev machine (AGENTS.md §5).
import { gzipSync } from "node:zlib";
import { MODELLED, buildEntry, buildEntryWith, hex, loadDataset, readDataset, readGolden, run } from "./lib/harness.mjs";

const HOST_ELEMENTARY = `///|
pub fn sin(x : Double) -> Double = "Math" "sin"

///|
pub fn cos(x : Double) -> Double = "Math" "cos"

///|
pub fn exp(x : Double) -> Double = "Math" "exp"

///|
pub fn log(x : Double) -> Double = "Math" "log"

///|
pub fn log1p(x : Double) -> Double = "Math" "log1p"

///|
pub fn log10(x : Double) -> Double = "Math" "log10"

///|
pub fn pow(base : Double, exponent : Double) -> Double = "Math" "pow"
`;

async function measureLogp(wasmBytes, datasets, weeksPerYear) {
  const { instance } = await WebAssembly.instantiate(wasmBytes, { Math });
  const e = instance.exports;
  const out = { datasets: {}, fingerprint: "" };
  for (const dataset of datasets) {
    const n = loadDataset(e, dataset, weeksPerYear);
    let maxValueError = 0;
    let maxGradError = 0;
    for (const point of dataset.points) {
      point.theta.forEach((v, i) => e.bench_set_theta(i, v));
      const logp = e.bench_logp(1);
      maxValueError = Math.max(maxValueError, Math.abs((logp - point.logp) / point.logp));
      out.fingerprint += hex(logp);
      for (let i = 0; i < n; i++) {
        const g = e.bench_grad(i);
        maxGradError = Math.max(maxGradError, Math.abs((g - point.grad[i]) / point.grad[i]));
        out.fingerprint += hex(g);
      }
    }
    dataset.points[0].theta.forEach((v, i) => e.bench_set_theta(i, v));
    const calls = 500;
    e.bench_logp(calls);
    const samples = [];
    for (let i = 0; i < 31; i++) {
      const start = performance.now();
      e.bench_logp(calls);
      samples.push((performance.now() - start) / calls);
    }
    samples.sort((a, b) => a - b);
    out.datasets[dataset.name] = {
      n_params: n,
      max_value_error: maxValueError,
      max_grad_error: maxGradError,
      microseconds_per_call: { median: samples[15] * 1000, min: samples[0] * 1000, max: samples[30] * 1000 },
    };
  }
  return out;
}

const golden = readGolden("logp_grad.json");
await run({
  name: "elementary",
  variants: {
    moonbit: buildEntry(),
    host: buildEntryWith({ "num/elementary.mbt": HOST_ELEMENTARY, "num/moon.pkg": "" }),
  },
  datasets: MODELLED.map((name) => readDataset(name, { points: golden[name].points })),
  measure: measureLogp,
  describe: (bytes) => ({
    wasm_bytes: bytes.length,
    wasm_gzip_bytes: gzipSync(bytes, { level: 9 }).length,
    imports: WebAssembly.Module.imports(new WebAssembly.Module(bytes)).map((i) => `${i.module}.${i.name}`),
  }),
});
