// exp, log, sin and cos from MoonBit's own code and from the host's Math: size, imports and the
// time of logp_and_grad (docs/dev/TOOLCHAIN.md "Elementary functions").
//   node bench/timing/elementary.mjs [--browsers]
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { gzipSync } from "node:zlib";
import { root } from "../lib/repo.mjs";
import { MODELLED, buildEntry, buildEntryWith, hex, loadDataset, readDataset, readGolden, run } from "../lib/harness.mjs";

const HOST_FUNCTIONS = ["sin", "cos", "exp", "log", "log1p", "log10", "pow"];

// num/elementary.mbt with each function of HOST_FUNCTIONS bound to the host's Math instead.
function hostElementary() {
  const own = readFileSync(join(root, "num/elementary.mbt"), "utf8");
  return own.replace(/pub fn (\w+)\(([^)]*)\) -> Double \{\n[^}]*\}/g, (whole, name, args) =>
    HOST_FUNCTIONS.includes(name) ? `pub fn ${name}(${args}) -> Double = "Math" "${name}"` : whole,
  );
}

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
    host: buildEntryWith({ "num/elementary.mbt": hostElementary() }),
  },
  datasets: MODELLED.map((name) => readDataset(name, { points: golden[name].points })),
  measure: measureLogp,
  describe: (bytes) => ({
    wasm_bytes: bytes.length,
    wasm_gzip_bytes: gzipSync(bytes, { level: 9 }).length,
    imports: WebAssembly.Module.imports(new WebAssembly.Module(bytes)).map((i) => `${i.module}.${i.name}`),
  }),
});
