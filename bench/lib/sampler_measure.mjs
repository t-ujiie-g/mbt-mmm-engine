// What timing/sampler.mjs and checks/posterior.mjs share: the settings of a run and the function
// that runs them on the bench entry. The function also runs in a page, so it uses nothing but
// loadDataset and the web platform.
import { loadDataset, readDataset, readDescribed, readGolden } from "./harness.mjs";

export const CHAINS = 4;
export const DRAWS = 1000;
// The seed of the comparison with posterior.json (COMMANDS.md "Goldens").
export const POSTERIOR_SEED = 20261205;
// A setting that names nothing but itself runs under the engine's own defaults (MODEL.md
// "Sampler"), which the entry reads from the engine: they are not repeated here.
export const DEFAULTS = { name: "defaults", defaults: true };

export const setting = (scale_from, target_accept, warmup, draws = DRAWS) => ({
  name: `${scale_from} ${target_accept} ${warmup}+${draws}`,
  scale_from,
  target_accept,
  warmup,
  draws,
  chains: CHAINS,
});

// A modelled dataset with what PyMC found for each parameter, in the order the entry stores them.
export function readModelled(name, settings, seeds) {
  const p = readGolden("posterior.json")[name].parameters;
  const posterior = [...p.log_roi, ...p.alpha, ...p.ec, ...p.b, p.sigma].map(({ mean, sd, q05, q95 }) => ({ mean, sd, q05, q95 }));
  return readDataset(name, { posterior, settings, seeds });
}

// A dataset of channels.json with what PyMC found for each coordinate the sampler draws
// (`unconstrained` in posterior_channels.json), which is what the entry stores for it.
export function readDescribedModelled(name, settings, seeds) {
  const posterior = readGolden("posterior_channels.json")[name].unconstrained.map(({ mean, sd, q05, q95 }) => ({ mean, sd, q05, q95 }));
  return readDescribed(name, readGolden("channels.json")[name], { posterior, settings, seeds });
}

// The bounds of the comparison with PyMC (COMMANDS.md "Goldens") are defined in the function,
// which is all of this file a page receives; it returns them as `bounds`.
export async function measureSampler(wasmBytes, datasets, weeksPerYear) {
  const BOUNDS = { meanError: 0.2, sdRatio: [0.85, 1.15], quantileError: 0.3, maxRhat: 1.01, minEss: 400 };
  const { instance } = await WebAssembly.instantiate(wasmBytes, {});
  const e = instance.exports;
  const bits = new BigUint64Array(1);
  const asDouble = new Float64Array(bits.buffer);
  const median = (values) => {
    const sorted = [...values].sort((a, b) => a - b);
    return (sorted[Math.floor((sorted.length - 1) / 2)] + sorted[Math.ceil((sorted.length - 1) / 2)]) / 2;
  };
  const quantile = (sorted, share) => {
    const at = share * (sorted.length - 1);
    const below = Math.floor(at);
    const above = Math.min(below + 1, sorted.length - 1);
    return sorted[below] + (at - below) * (sorted[above] - sorted[below]);
  };
  const out = { datasets: {}, fingerprint: "", bounds: BOUNDS };
  for (const dataset of datasets) {
    const n = loadDataset(e, dataset, weeksPerYear);
    const settings = {};
    for (const s of dataset.settings) {
      const runs = [];
      for (const seed of dataset.seeds) {
        if (s.defaults) e.bench_sampler_prepare_default();
        else e.bench_sampler_prepare(s.chains, s.warmup, s.draws, s.target_accept, s.scale_from === "draws" ? 0 : 1);
        const chains = e.bench_sampler_chains();
        const draws = e.bench_sampler_draws();
        const ms = [];
        let gradients = 0;
        let warmupGradients = 0;
        let divergent = 0;
        const steps = [];
        for (let chain = 0; chain < chains; chain++) {
          let spent = 0;
          let start = performance.now();
          e.bench_sampler_start(seed, chain);
          spent += performance.now() - start;
          for (;;) {
            start = performance.now();
            const left = e.bench_sampler_advance(100);
            spent += performance.now() - start;
            if (left <= 0) break;
            // Lets the page breathe between slices; the pause is not counted. A message, not a
            // timer: browsers slow the timers of a tab that is not in front down to one a second.
            await new Promise((resolve) => {
              const channel = new MessageChannel();
              channel.port1.onmessage = () => {
                channel.port1.close();
                resolve();
              };
              channel.port2.postMessage(0);
            });
          }
          ms.push(spent);
          gradients += e.bench_sampler_gradients(chain);
          warmupGradients += e.bench_sampler_warmup_gradients(chain);
          divergent += e.bench_sampler_divergent(chain);
          steps.push(e.bench_sampler_step(chain));
        }
        let maxRhat = 0;
        let minEss = Infinity;
        let meanError = 0;
        let quantileError = 0;
        let sdLow = Infinity;
        let sdHigh = 0;
        let checksum = 0xcbf29ce484222325n;
        for (let p = 0; p < n; p++) {
          const values = [];
          for (let chain = 0; chain < chains; chain++) {
            for (let d = 0; d < draws; d++) {
              const value = e.bench_sampler_draw(p, chain, d);
              values.push(value);
              asDouble[0] = value;
              checksum = BigInt.asUintN(64, (checksum ^ bits[0]) * 0x100000001b3n);
            }
          }
          const mean = values.reduce((a, b) => a + b, 0) / values.length;
          const sd = Math.sqrt(values.reduce((a, b) => a + (b - mean) * (b - mean), 0) / values.length);
          values.sort((a, b) => a - b);
          maxRhat = Math.max(maxRhat, e.bench_sampler_rhat(p));
          minEss = Math.min(minEss, e.bench_sampler_ess(p));
          if (!dataset.posterior) continue;
          const want = dataset.posterior[p];
          meanError = Math.max(meanError, Math.abs(mean - want.mean) / want.sd);
          sdLow = Math.min(sdLow, sd / want.sd);
          sdHigh = Math.max(sdHigh, sd / want.sd);
          quantileError = Math.max(
            quantileError,
            Math.abs(quantile(values, 0.05) - want.q05) / want.sd,
            Math.abs(quantile(values, 0.95) - want.q95) / want.sd,
          );
        }
        const converged = maxRhat < BOUNDS.maxRhat && minEss > BOUNDS.minEss;
        const msSlowest = Math.max(...ms);
        const msTotal = ms.reduce((a, b) => a + b, 0);
        const fingerprint = checksum.toString(16).padStart(16, "0");
        out.fingerprint += fingerprint;
        runs.push({
          seed,
          ms_chains: ms,
          ms_slowest: msSlowest,
          ms_total: msTotal,
          gradients,
          warmup_gradients: warmupGradients,
          divergent,
          step_sizes: steps,
          max_rhat: maxRhat,
          min_ess_bulk: minEss,
          ess_per_second_slowest: minEss / (msSlowest / 1000),
          ess_per_second_total: minEss / (msTotal / 1000),
          mean_error_sd: dataset.posterior ? meanError : null,
          sd_ratio: dataset.posterior ? [sdLow, sdHigh] : null,
          quantile_error_sd: dataset.posterior ? quantileError : null,
          within_bounds: dataset.posterior
            ? meanError <= BOUNDS.meanError &&
              sdLow >= BOUNDS.sdRatio[0] &&
              sdHigh <= BOUNDS.sdRatio[1] &&
              quantileError <= BOUNDS.quantileError &&
              converged
            : null,
          converged,
          draws_checksum: fingerprint,
        });
      }
      const of = (key) => runs.map((r) => r[key]);
      settings[s.name] = {
        ...s,
        summary: {
          runs: runs.length,
          within_bounds: runs.filter((r) => r.within_bounds).length,
          converged: runs.filter((r) => r.converged).length,
          without_divergence: runs.filter((r) => r.divergent === 0).length,
          divergent_total: of("divergent").reduce((a, b) => a + b, 0),
          max_rhat: { median: median(of("max_rhat")), max: Math.max(...of("max_rhat")) },
          min_ess_bulk: { median: median(of("min_ess_bulk")), min: Math.min(...of("min_ess_bulk")) },
          gradients: { median: median(of("gradients")), max: Math.max(...of("gradients")) },
          ms_slowest: { median: median(of("ms_slowest")), max: Math.max(...of("ms_slowest")) },
          ms_total: { median: median(of("ms_total")), max: Math.max(...of("ms_total")) },
          ess_per_second_slowest: { median: median(of("ess_per_second_slowest")), min: Math.min(...of("ess_per_second_slowest")) },
          mean_error_sd_max: dataset.posterior ? Math.max(...of("mean_error_sd")) : null,
          quantile_error_sd_max: dataset.posterior ? Math.max(...of("quantile_error_sd")) : null,
          sd_ratio: dataset.posterior
            ? [Math.min(...runs.map((r) => r.sd_ratio[0])), Math.max(...runs.map((r) => r.sd_ratio[1]))]
            : null,
        },
        runs,
      };
    }
    out.datasets[dataset.name] = { n_params: n, settings };
  }
  return out;
}

