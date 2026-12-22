// Which coordinates of geo_47 do not converge under the engine's defaults, whether the national
// results are among them, why, and what some remedies do. Keeps every chain's draws in --cache, so
// a stopped run goes on, and a setting of more draws gives the shorter run by its first draws.
//   node bench/decisions/geo_convergence.mjs --cache DIR [--settings a,b] [--seeds 20261205,1]
//   node bench/decisions/geo_convergence.mjs --cache DIR --report   (every run kept, no new one)
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { isMainThread } from "node:worker_threads";
import { flag, option } from "../lib/args.mjs";
import { checkDiagnostics, essBulk, rhat } from "../lib/diagnostics.mjs";
import { WEEKS_PER_YEAR, buildEntry, buildEntryWith, fixtureConfig, loadDataset, readDescription, readGeoDataset, replaced } from "../lib/harness.mjs";
import { writeResult } from "../lib/results.mjs";
import { CHAINS, POSTERIOR_SEED } from "../lib/sampler_measure.mjs";
import { quantile, sum } from "../lib/stats.mjs";
import { answerJobs, runAll, trialData } from "../lib/trials.mjs";

// `keep` reads only the first draws of a longer run; `variant` is the engine it runs on.
const SETTINGS = {
  defaults: { variant: "engine", run: "long", warmup: 1000, draws: 4000, keep: 2000 },
  draws_4000: { variant: "engine", run: "long", warmup: 1000, draws: 4000, keep: 4000 },
  // The defaults alone, for a seed whose longer run is not wanted.
  defaults_only: { variant: "engine", run: "defaults", warmup: 1000, draws: 2000, keep: 2000 },
  depth_12: { variant: "depth_12", run: "depth_12", warmup: 1000, draws: 2000, keep: 2000 },
  warmup_2000: { variant: "engine", run: "warmup_2000", warmup: 2000, draws: 2000, keep: 2000 },
  mean_geo: { variant: "mean_geo", run: "mean_geo", warmup: 1000, draws: 2000, keep: 2000 },
  // Another model, not a setting of the sampler: a tighter prior on the spread between geos.
  eta_sd_0_5: { variant: "eta_sd_0_5", run: "eta_sd_0_5", warmup: 1000, draws: 2000, keep: 2000 },
  eta_sd_0_1: { variant: "eta_sd_0_1", run: "eta_sd_0_1", warmup: 1000, draws: 2000, keep: 2000 },
};
const TARGET = 0.99;
const short = (x) => Number(x.toPrecision(5));

// The places of the blocks in the vector of a geo model (MODEL.md "Parameter vector").
function layout(dataset) {
  const G = dataset.geos.length;
  const C = dataset.channels.length;
  const R = dataset.channels.filter((c) => c.variable === "reach_frequency").length;
  const Kc = dataset.controls.length;
  const { n_knots: knots, fourier_order: order } = fixtureConfig(dataset.kpi[0].length, WEEKS_PER_YEAR);
  const sizes = { log_roi: C, logit_alpha: C, ec: C, log_slope: R, knot: knots, season: 2 * order, control: Kc, log_sigma: 1, log_eta: C, z: G * C, tau: G - 1, log_xi: Kc, dev: G * Kc };
  const at = {};
  let n = 0;
  for (const [block, size] of Object.entries(sizes)) {
    at[block] = n;
    n += size;
  }
  return { sizes, at, n, G, C, Kc };
}

// The engine with the knots at the level of the mean geo instead of the most populous one's: a
// shift of coordinates (the same posterior), written into a copy of the tree.
function meanGeoEntry({ at, sizes, G }) {
  const shift = (theta, sign) => `
      let mut level = 0.0
      for i in 0..<${sizes.tau} { level += ${theta}[${at.tau} + i] }
      level = level / ${G}.0
      for k in 0..<${sizes.knot} { ${theta}[${at.knot} + k] = ${theta}[${at.knot} + k] ${sign} level }`;
  return buildEntryWith({
    ...replaced(
      "model/geo_model.mbt",
      "(theta, grad) => geo_logp_and_grad(theta, data, work, grad)",
      `let moved = FixedArray::make(data.n_params(), 0.0)
      (theta, grad) => {
      for i in 0..<moved.length() { moved[i] = theta[i] }${shift("moved", "-")}
      let logp = geo_logp_and_grad(moved, data, work, grad)
      let mut pull = 0.0
      for k in 0..<${sizes.knot} { pull += grad[${at.knot} + k] }
      for i in 0..<${sizes.tau} { grad[${at.tau} + i] = grad[${at.tau} + i] - pull / ${G}.0 }
      logp
      }`,
    ),
    ...replaced("bench/entry/sampler.mbt", "mode: p.model.quick_estimate().theta,", `mode: { let start = p.model.quick_estimate().theta${shift("start", "+")}\n start },`),
  });
}

// One chain, its draws written to `job.file` (parameter by draw) and its facts beside them.
function runChain(_, job) {
  const e = new WebAssembly.Instance(new WebAssembly.Module(readFileSync(job.wasm)), {}).exports;
  const n = loadDataset(e, job.dataset, WEEKS_PER_YEAR);
  e.bench_sampler_prepare(CHAINS, job.warmup, job.draws, TARGET, 0);
  e.bench_sampler_start(job.seed, job.chain);
  e.bench_sampler_advance(job.warmup);
  const gradients = [];
  const depths = [];
  let taken = e.bench_sampler_gradients(job.chain);
  let deep = 0;
  for (let d = 0; d < job.draws; d++) {
    e.bench_sampler_advance(1);
    gradients.push(e.bench_sampler_gradients(job.chain) - taken);
    depths.push(e.bench_sampler_depths(job.chain) - deep);
    taken += gradients[d];
    deep += depths[d];
  }
  const values = new Float64Array(n * job.draws);
  for (let p = 0; p < n; p++) for (let d = 0; d < job.draws; d++) values[p * job.draws + d] = e.bench_sampler_draw(p, job.chain, d);
  const facts = { n, warmup_gradients: e.bench_sampler_warmup_gradients(job.chain), step: e.bench_sampler_step(job.chain), divergent: e.bench_sampler_divergent(job.chain), gradients, depths };
  writeFileSync(`${job.file}.bin`, values);
  writeFileSync(`${job.file}.json`, JSON.stringify(facts));
  return { file: job.file };
}

const meanOf = (xs) => sum(xs) / xs.length;
function correlation(a, b) {
  const [ma, mb] = [meanOf(a), meanOf(b)];
  let ab = 0, aa = 0, bb = 0;
  for (let i = 0; i < a.length; i++) {
    ab += (a[i] - ma) * (b[i] - mb);
    aa += (a[i] - ma) ** 2;
    bb += (b[i] - mb) ** 2;
  }
  return ab / Math.sqrt(aa * bb);
}

// The largest and smallest eigenvalue of the draws' correlation matrix by power iteration, with
// the coordinates that weigh most in each direction: what a diagonal scale leaves to the tree.
function extremes(columns, names) {
  const n = columns.length;
  const scaled = columns.map((c) => {
    const m = meanOf(c);
    const norm = Math.sqrt(sum(c.map((v) => (v - m) ** 2)));
    return c.map((v) => (v - m) / norm);
  });
  const matrix = scaled.map((a) => Float64Array.from(scaled, (b) => a.reduce((s, v, i) => s + v * b[i], 0)));
  const power = (shift) => {
    let v = Float64Array.from({ length: n }, (_, i) => 1 + Math.sin(i));
    let value = 0;
    for (let k = 0; k < 4000; k++) {
      const w = matrix.map((row, i) => (shift === null ? 0 : shift * v[i]) + (shift === null ? 1 : -1) * row.reduce((s, x, j) => s + x * v[j], 0));
      value = Math.sqrt(sum(w.map((x) => x * x)));
      v = Float64Array.from(w, (x) => x / value);
    }
    const top = Array.from(v, (x, i) => [names[i], short(x)]).sort((a, b) => Math.abs(b[1]) - Math.abs(a[1])).slice(0, 8);
    return { value: short(shift === null ? value : shift - value), top };
  };
  const largest = power(null);
  return { largest, smallest: power(largest.value) };
}

// The coordinates each of `series` moves with most, the intercepts left out: they move together.
const tiedTo = (series, columns, names) =>
  Object.fromEntries(
    Object.entries(series).map(([name, values]) => {
      const rows = columns.map((c, p) => [names[p], short(correlation(values, c))]).filter(([n]) => n !== name && !n.startsWith("tau["));
      return [name, rows.sort((a, b) => Math.abs(b[1]) - Math.abs(a[1])).slice(0, 6)];
    }),
  );

// The ROI of television has two modes, one on each side of TV_VALLEY: how the chains share them, and
// what goes with each.
const TV_VALLEY = 1;
function modesOfTv(chainsOf, names) {
  const roi = chainsOf[names.indexOf("log_roi[tv]")].map((c) => c.map(Math.exp));
  const sigmoid = (x) => 1 / (1 + Math.exp(-x));
  const alpha = chainsOf[names.indexOf("logit_alpha[tv]")].map((c) => c.map(sigmoid));
  const ec = chainsOf[names.indexOf("ec[tv]")].map((c) => c.map((x) => 0.1 + 9.9 * sigmoid(x)));
  const middle = (series, below) => short(quantile(Float64Array.from(series.flatMap((c, i) => Array.from(c).filter((_, d) => roi[i][d] < TV_VALLEY === below))).sort(), 0.5));
  const mode = (below) => ({ roi: middle(roi, below), alpha: middle(alpha, below), ec: middle(ec, below) });
  return {
    below: mode(true),
    above: mode(false),
    share_below_chains: roi.map((c) => short(c.filter((v) => v < TV_VALLEY).length / c.length)),
    crossings_chains: roi.map((c) => c.reduce((n, v, d) => n + (d > 0 && v < TV_VALLEY !== c[d - 1] < TV_VALLEY ? 1 : 0), 0)),
  };
}

// The national quantities of every draw, by name: each ROI and share, the baseline's share, and
// the baseline of the country every eighth week (MODEL.md "Results of a geo model").
function nationalOf(dataset, { at, sizes, G, C, Kc }, columns) {
  const T = dataset.kpi[0].length;
  const total = sum(dataset.kpi.map(sum));
  const spend = dataset.spend.map((s) => (typeof s[0] === "number" ? sum(s) : sum(s.map(sum))));
  const out = {};
  const draws = columns[0].length;
  const names = dataset.names;
  const share = [];
  for (let c = 0; c < C; c++) {
    const roi = columns[c].map(Math.exp);
    out[`roi[${names[c]}]`] = roi;
    share.push(roi.map((v) => (v * spend[c]) / total));
  }
  out.baseline_share = Float64Array.from({ length: draws }, (_, d) => 1 - sum(share.map((s) => s[d])));
  const perHead = dataset.kpi.flatMap((row, g) => row.map((v) => v / dataset.population[g]));
  const ybar = meanOf(perHead);
  const sd = Math.sqrt(meanOf(perHead.map((v) => (v - ybar) ** 2)));
  const people = sum(dataset.population);
  const g0 = dataset.population.indexOf(Math.max(...dataset.population));
  const controls = dataset.controls.map((series) => {
    const national = typeof series[0] === "number";
    const flat = national ? series : series.flat();
    const m = meanOf(flat);
    const s = Math.sqrt(meanOf(flat.map((v) => (v - m) ** 2)));
    return (g, t) => ((national ? series[t] : series[g][t]) - m) / s;
  });
  const order = sizes.season / 2;
  for (let t = 0; t < T; t += 8) {
    const row = new Float64Array(draws);
    const place = (t * (sizes.knot - 1)) / (T - 1);
    for (let d = 0; d < draws; d++) {
      let shared = 0;
      for (let k = 0; k < sizes.knot; k++) shared += Math.max(0, 1 - Math.abs(place - k)) * columns[at.knot + k][d];
      for (let k = 0; k < order; k++) {
        const angle = (2 * Math.PI * (k + 1) * t) / WEEKS_PER_YEAR;
        shared += Math.sin(angle) * columns[at.season + 2 * k][d] + Math.cos(angle) * columns[at.season + 2 * k + 1][d];
      }
      let level = 0;
      for (let g = 0; g < G; g++) {
        let own = g === g0 ? 0 : columns[at.tau + (g < g0 ? g : g - 1)][d];
        for (let k = 0; k < Kc; k++) own += controls[k](g, t) * (columns[at.control + k][d] + Math.exp(columns[at.log_xi + k][d]) * columns[at.dev + g * Kc + k][d]);
        level += dataset.population[g] * own;
      }
      row[d] = (people * shared + level) * sd + ybar * people;
    }
    out[`baseline[week ${t}]`] = row;
  }
  return out;
}

if (!isMainThread) answerJobs(runChain);
else {
  checkDiagnostics();
  const cache = option("--cache", null, String);
  if (cache === null) throw new Error("geo_convergence.mjs: --cache DIR is where the draws are kept");
  const chosen = option("--settings", Object.keys(SETTINGS), (s) => s.split(","));
  const seeds = option("--seeds", [POSTERIOR_SEED, 1], (s) => s.split(",").map(Number));
  const description = readDescription("geo_47");
  const dataset = { ...readGeoDataset("geo_47", description), names: description.channels.map((c) => c.name) };
  const places = layout(dataset);
  const { at, sizes, G, C, Kc } = places;

  const variants = {
    engine: () => buildEntry(),
    depth_12: () => buildEntryWith(replaced("sampler/settings.mbt", "SAMPLER_MAX_DEPTH : Int32 = 10", "SAMPLER_MAX_DEPTH : Int32 = 12")),
    mean_geo: () => meanGeoEntry(places),
    eta_sd_0_5: () => buildEntryWith(replaced("model/geo_data.mbt", "ETA_SD : Double = 1.0", "ETA_SD : Double = 0.5")),
    eta_sd_0_1: () => buildEntryWith(replaced("model/geo_data.mbt", "ETA_SD : Double = 1.0", "ETA_SD : Double = 0.1")),
  };
  const jobs = [];
  for (const seed of flag("--report") ? [] : seeds) {
    for (const s of chosen) {
      const { variant, run, warmup, draws } = SETTINGS[s];
      const wasm = join(cache, `${variant}.wasm`);
      for (let chain = 0; chain < CHAINS; chain++) {
        const file = join(cache, `${run}_${seed}_${chain}`);
        if (existsSync(`${file}.json`) || jobs.some((j) => j.file === file)) continue;
        if (!existsSync(wasm)) writeFileSync(wasm, variants[variant]());
        jobs.push({ wasm, dataset, warmup, draws, seed, chain, file });
      }
    }
  }
  if (jobs.length > 0) await runAll(new URL(import.meta.url), jobs, (progress, { file }) => console.log(`${progress} ${file}`));

  const geoNames = (block, per, inner) => dataset.geos.flatMap((g) => inner.map((x) => `${block}[${g},${x}]`));
  const g0 = dataset.population.indexOf(Math.max(...dataset.population));
  const names = [
    ...["log_roi", "logit_alpha", "ec"].flatMap((b) => dataset.names.map((c) => `${b}[${c}]`)),
    ...dataset.channels.flatMap((c, i) => (c.variable === "reach_frequency" ? [`log_slope[${dataset.names[i]}]`] : [])),
    ...description.base_columns,
    ...description.control_names,
    "log_sigma",
    ...dataset.names.map((c) => `log_eta[${c}]`),
    ...geoNames("z", C, dataset.names),
    ...dataset.geos.filter((_, g) => g !== g0).map((g) => `tau[${g}]`),
    ...description.control_names.map((c) => `log_xi[${c}]`),
    ...geoNames("dev", Kc, description.control_names),
  ];
  if (names.length !== places.n) throw new Error(`${names.length} names of ${places.n} parameters`);

  const runs = [];
  for (const seed of seeds) {
    for (const s of chosen) {
      const { variant, run, warmup, draws, keep } = SETTINGS[s];
      if (!Array.from({ length: CHAINS }, (_, c) => existsSync(join(cache, `${run}_${seed}_${c}.json`))).every(Boolean)) continue;
      const facts = Array.from({ length: CHAINS }, (_, c) => JSON.parse(readFileSync(join(cache, `${run}_${seed}_${c}.json`), "utf8")));
      const stored = facts.map((_, c) => {
        const bytes = readFileSync(join(cache, `${run}_${seed}_${c}.bin`));
        return new Float64Array(bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength));
      });
      const chainsOf = Array.from({ length: places.n }, (_, p) => stored.map((v) => v.slice(p * draws, p * draws + keep)));
      if (variant === "mean_geo") {
        for (let c = 0; c < CHAINS; c++) {
          for (let d = 0; d < keep; d++) {
            let level = 0;
            for (let i = 0; i < sizes.tau; i++) level += chainsOf[at.tau + i][c][d] / G;
            for (let k = 0; k < sizes.knot; k++) chainsOf[at.knot + k][c][d] -= level;
          }
        }
      }
      const join1 = (chains) => {
        const all = new Float64Array(CHAINS * keep);
        chains.forEach((x, c) => all.set(x, c * keep));
        return all;
      };
      const pooled = chainsOf.map(join1);
      const measure = (chains) => ({ rhat: short(rhat(chains)), ess_bulk: short(essBulk(chains)) });
      const coordinates = names.map((name, p) => {
        const mean = meanOf(pooled[p]);
        return { name, ...measure(chainsOf[p]), mean: short(mean), sd: short(Math.sqrt(meanOf(pooled[p].map((v) => (v - mean) ** 2)))) };
      });
      const worstOf = (rows) => ({ max_rhat: rows.reduce((a, b) => (b.rhat > a.rhat ? b : a)), min_ess_bulk: rows.reduce((a, b) => (b.ess_bulk < a.ess_bulk ? b : a)) });
      const blocks = Object.fromEntries(
        Object.entries(sizes).map(([block, size]) => {
          const rows = coordinates.slice(at[block], at[block] + size);
          const { max_rhat: r, min_ess_bulk: m } = worstOf(rows);
          return [block, { size, max_rhat: r.rhat, max_rhat_at: r.name, min_ess_bulk: m.ess_bulk, min_ess_bulk_at: m.name, failing: rows.filter((c) => !(c.rhat <= 1.01 && c.ess_bulk >= 400)).length }];
        }),
      );
      const national = Object.entries(nationalOf(dataset, places, pooled)).map(([name, all]) => {
        const sorted = Float64Array.from(all).sort();
        return { name, ...measure(Array.from({ length: CHAINS }, (_, c) => all.slice(c * keep, (c + 1) * keep))), q05: short(quantile(sorted, 0.05)), q50: short(quantile(sorted, 0.5)), q95: short(quantile(sorted, 0.95)) };
      });
      const kept = facts.map((f) => ({ gradients: f.gradients.slice(0, keep), depths: f.depths.slice(0, keep) }));
      const cap = variant === "depth_12" ? 12 : 10;
      const sampling = sum(kept.map((f) => sum(f.gradients)));
      const gradients = sampling + sum(facts.map((f) => f.warmup_gradients));
      const level = Float64Array.from({ length: CHAINS * keep }, (_, d) => sum(Array.from({ length: sizes.tau }, (_, i) => pooled[at.tau + i][d])) / G);
      const { max_rhat: worstRhat, min_ess_bulk: worstEss } = worstOf(coordinates);
      const summary = {
        setting: s === "defaults_only" ? "defaults" : s,
        seed,
        warmup,
        draws: keep,
        max_depth: cap,
        gradients,
        warmup_gradients: gradients - sampling,
        gradients_per_draw: short(sampling / CHAINS / keep),
        step_sizes: facts.map((f) => short(f.step)),
        mean_tree_depth: short(meanOf(kept.flatMap((f) => f.depths))),
        at_max_depth_chains: kept.map((f) => short(f.depths.filter((d) => d >= cap).length / keep)),
        full_trees_chains: kept.map((f) => short(f.gradients.filter((g) => g >= 2 ** cap - 1).length / keep)),
        divergent: sum(facts.map((f) => f.divergent)),
        max_rhat: worstRhat.rhat,
        max_rhat_at: worstRhat.name,
        min_ess_bulk: worstEss.ess_bulk,
        min_ess_bulk_at: worstEss.name,
        failing: coordinates.filter((c) => !(c.rhat <= 1.01 && c.ess_bulk >= 400)).map((c) => c.name),
        ess_per_million_gradients: short((1e6 * worstEss.ess_bulk) / gradients),
        blocks,
        national,
        knot_with_mean_tau: Array.from({ length: sizes.knot }, (_, k) => short(correlation(pooled[at.knot + k], level))),
        tied_to: tiedTo({ mean_tau: level, "log_roi[tv]": pooled[names.indexOf("log_roi[tv]")], "log_roi[video]": pooled[names.indexOf("log_roi[video]")] }, pooled, names),
        tv_modes: modesOfTv(chainsOf, names),
        coordinates,
      };
      if (s === chosen[0]) summary.correlation_matrix = extremes(pooled, names);
      runs.push(summary);
      console.log(JSON.stringify({ ...summary, coordinates: undefined, national: undefined, blocks: undefined }));
    }
  }
  writeResult("geo_convergence", { dataset: "geo_47", true_roi: Object.fromEntries(dataset.names.map((c, i) => [c, trialData("geo-47-truth")[i]])), chains: CHAINS, target_accept: TARGET, settings: SETTINGS, runs });
}
