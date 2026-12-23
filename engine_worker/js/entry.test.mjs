// The wasm-gc entry the workers load, run in Node against what the engine computes without it
// (docs/dev/COMMANDS.md "MoonBit").
//   node --test engine_worker/js/entry.test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { test } from "node:test";
import { WEEKS_PER_YEAR, buildEntry, fixtureConfig, loadDataset, readDataset, readDescribed, readGeoDataset, readGolden, root } from "../../bench/lib/harness.mjs";
import { LIMITS } from "../../npm/src/limits.ts";
import * as glue from "./engine.mjs";
import { MAX_INPUT_BYTES, call, instantiate, readOutput, writeInput } from "./host.mjs";

const ERROR_INPUT = -1;
const ERROR_DATA = -2;
const ERROR_CHANNEL = -3;
const ERROR_SCALE = -4;
const ERROR_KNOTS = -5;
const PRIORS = ["roi_mu", "roi_sd", "share_a", "share_b", "alpha_a", "alpha_b", "ec_mu", "ec_sd", "slope_mu", "slope_sd"];

const benchEngine = (await WebAssembly.instantiate(buildEntry(), {})).instance.exports;
const wasm = readFileSync(join(root, "_build/wasm-gc/release/build/engine_worker/engine_worker.wasm"));
const engine = await instantiate(wasm);

const dataset = readDataset("weekly_3ch");
const T = dataset.kpi.length;
const C = dataset.spend.length;
const zeros = new Array(T).fill(0);

// The baseline of weekly_3ch in its goldens (fixtureConfig), which the bench entry builds too.
const FIXTURE = fixtureConfig(T, WEEKS_PER_YEAR);

// Pushes the first `n` periods of weekly_3ch with the default priors (a channel's spend as its
// variable) and builds its model with the baseline of the goldens of the whole dataset, which the
// holdout of fit.json keeps; returns the number of parameters.
function build(e = engine, n = T) {
  const head = (series) => series.slice(0, n);
  writeInput(e, head(dataset.kpi));
  assert.equal(e.mmm_set_kpi(), n);
  dataset.controls.forEach((series, j) => {
    writeInput(e, head(series));
    assert.equal(e.mmm_push_control(), j + 1);
  });
  const priors = call(e, "mmm_default_priors", [], 0);
  dataset.spend.forEach((series, c) => {
    writeInput(e, [...priors, ...head(series), ...head(series), ...head(zeros)]);
    assert.equal(e.mmm_push_channel(0, 0), c + 1);
  });
  const c = FIXTURE;
  return e.mmm_build(c.n_knots, c.fourier_order, c.period, c.max_lag, c.season_sd, c.season_power, c.group_rho, -1, 1);
}

// Dataset `name` with a description of its channels and its config: that of channels.json, or
// else its spend as each channel's variable with the default priors and the baseline of the goldens.
// A golden's config without the prior keys was made with those of the datasets (MODEL.md "Defaults").
function describedOf(name) {
  const description = readGolden("channels.json")[name];
  if (description) {
    const d = readDescribed(name, description);
    return { d, config: { ...fixtureConfig(d.kpi.length, WEEKS_PER_YEAR), ...description.config } };
  }
  const d = readDataset(name);
  const n = d.kpi.length;
  const priors = glue.defaultPriors(engine, "media");
  return {
    d: {
      ...d,
      media: d.spend,
      frequency: d.spend.map(() => new Array(n).fill(0)),
      channels: d.spend.map(() => ({ variable: "media", effect: "roi", priors })),
      kpi_value: 1,
    },
    config: fixtureConfig(n, WEEKS_PER_YEAR),
  };
}

// Pushes a described dataset and builds its model; returns the number of parameters.
function buildDescribed({ d, config }) {
  writeInput(engine, d.kpi);
  assert.equal(engine.mmm_set_kpi(), d.kpi.length);
  d.controls.forEach((series, j) => {
    writeInput(engine, series);
    assert.equal(engine.mmm_push_control(), j + 1);
  });
  d.channels.forEach((c, i) => {
    writeInput(engine, [...PRIORS.map((key) => c.priors[key]), ...d.spend[i], ...d.media[i], ...d.frequency[i]]);
    const word = glue.flagWord(c.flags ?? []);
    assert.equal(engine.mmm_push_channel(c.variable === "reach_frequency" ? 1 : 0, c.effect === "share" ? 1 : 0, word), i + 1);
  });
  return engine.mmm_build(
    config.n_knots,
    config.fourier_order,
    config.period,
    config.max_lag,
    config.season_sd,
    config.season_power,
    config.group_rho,
    -1,
    d.kpi_value,
  );
}

// Builds the model of the first `n` periods and pools `draws` as one chain.
function pool(draws, n = T) {
  build(engine, n);
  writeInput(engine, draws.flat());
  assert.equal(engine.mmm_pool_chain(0), 1);
}

test("the default config and priors are those of MODEL.md", () => {
  // Three years of weeks: a knot a year plus one, order 8, the seasonal prior 1 / k, rho 0.5.
  assert.deepEqual([...call(engine, "mmm_default_config", [], T, WEEKS_PER_YEAR)], [4, 8, WEEKS_PER_YEAR, 8, 1, 1, 0.5, -1]);
  assert.equal(call(engine, "mmm_default_config", [], 36, 12)[1], 6);
  assert.equal(call(engine, "mmm_default_config", [], 51, WEEKS_PER_YEAR)[1], 0);
  // A config without the seasonal prior and the correlation of groups (NaN) takes their defaults.
  const c = FIXTURE;
  const quickWith = (sd, power, rho) => {
    build();
    assert.ok(engine.mmm_build(c.n_knots, c.fourier_order, c.period, c.max_lag, sd, power, rho, -1, 1) > 0);
    return call(engine, "mmm_quick", []);
  };
  const absent = quickWith(NaN, NaN, NaN);
  assert.deepEqual(absent, quickWith(1, 1, 0.5));
  assert.notDeepEqual(absent, quickWith(5, 0, 0));
  assert.equal(call(engine, "mmm_default_priors", [], 0).length, PRIORS.length);
  assert.equal(call(engine, "mmm_default_priors", [], 1).length, PRIORS.length);
  assert.equal(engine.mmm_default_priors(2), ERROR_INPUT);
  assert.equal(engine.mmm_default_config(0, WEEKS_PER_YEAR), ERROR_INPUT);
  assert.equal(engine.mmm_default_config(T, 0.5), ERROR_INPUT);
});

test("the recurring peaks of the KPI of peaks.json are peaks.json's runs", () => {
  for (const c of readGolden("peaks.json").cases) {
    assert.deepEqual(glue.recurringPeaks(engine, c.kpi, c.periods_per_year), c.runs.map(([first, length]) => ({ first, length })), c.name);
  }
  writeInput(engine, [1, 2, 3]);
  assert.equal(engine.mmm_recurring_peaks(0.5), ERROR_INPUT);
});

test("the calendar shares of the KPI and of each channel's variable are reliability.json's within 1e-9", () => {
  const same = (got, want, what) => assert.ok(Number.isNaN(want) ? Number.isNaN(got) : within(got, want, 1e-9), what);
  for (const [name, golden] of Object.entries(readGolden("reliability.json"))) {
    const { d } = describedOf(name);
    same(glue.calendarShare(engine, d.kpi, golden.periods_per_year), golden.data.kpi_calendar_share ?? NaN, `${name} kpi`);
    golden.data.channels.forEach((c, i) => same(glue.calendarShare(engine, d.media[i], golden.periods_per_year), c.calendar_share ?? NaN, `${name} ${i}`));
  }
  writeInput(engine, [1, 2, 3]);
  assert.equal(engine.mmm_calendar_share(0.5), ERROR_INPUT);
});

test("the limits are the engine's constants, and npm's copy of them is the same", () => {
  assert.equal(engine.mmm_limits(), 26);
  assert.deepEqual(glue.limits(engine), { ...LIMITS });
});

test("the prior steps and conversions are those of MODEL.md \"Priors as they are asked\"", () => {
  assert.deepEqual(glue.priorSteps(engine), {
    carryover: { unknown: { alpha_a: 1, alpha_b: 1 }, quick: { alpha_a: 1, alpha_b: 3 }, lasting: { alpha_a: 3, alpha_b: 2 } },
    saturation: { default: { ec_mu: 0.8, ec_sd: 0.8 }, early: { ec_mu: 0.4, ec_sd: 0.4 }, late: { ec_mu: 2, ec_sd: 1 } },
  });
  const range = glue.roiPriorFromRange(engine, 0.5, 3);
  assert.ok(within(range.roi_mu, 0.20273255405408225, 1e-14));
  assert.ok(within(range.roi_sd, 0.5446562052299007, 1e-14));
  const reading = glue.roiPriorReading(engine, range, 0.5);
  assert.ok(within(reading.low, 0.5, 1e-14) && within(reading.high, 3, 1e-14) && within(reading.above, 0.95, 1e-12));
  const fallback = glue.roiPriorReading(engine, { roi_mu: 0.2, roi_sd: 0.9 });
  assert.ok(within(fallback.above, 0.5879, 1e-4));
  const experiment = glue.roiPriorFromEstimate(engine, 1.8, 0.6);
  assert.ok(within(Math.exp(experiment.roi_mu + experiment.roi_sd ** 2 / 2), 1.8, 1e-14));
  for (const [low, high] of [[0, 1], [2, 2], [3, 1], [NaN, 1]]) assert.equal(glue.roiPriorFromRange(engine, low, high), null);
  for (const [estimate, se] of [[0, 1], [1, 0], [1, -1], [Infinity, 1]]) assert.equal(glue.roiPriorFromEstimate(engine, estimate, se), null);
  for (const [prior, value] of [[{ roi_mu: 0, roi_sd: 0 }, 1], [{ roi_mu: NaN, roi_sd: 1 }, 1], [{ roi_mu: 0, roi_sd: 1 }, 0]]) {
    assert.equal(glue.roiPriorReading(engine, prior, value), null);
  }
  const count = readGolden("channels.json").weekly_count;
  const paid = glue.paidTotalPrior(engine, count.kpi_total, count.spend_total);
  assert.ok(within(paid.roi_mu, count.channels[0].priors.roi_mu, 1e-12));
  assert.ok(within(paid.roi_sd, count.channels[0].priors.roi_sd, 1e-12));
  assert.equal(glue.paidTotalPrior(engine, count.kpi_total, []), null);
  assert.equal(glue.paidTotalPrior(engine, 0, count.spend_total), null);
  assert.equal(glue.paidTotalPrior(engine, count.kpi_total, [1, 0]), null);
});

// The same model in the bench entry, from a description of its channels so that its sampler keeps
// every coordinate it draws.
function buildInBench() {
  const priors = [...call(engine, "mmm_default_priors", [], 0)];
  const described = {
    ...dataset,
    media: dataset.spend,
    frequency: dataset.spend.map(() => zeros),
    channels: dataset.spend.map(() => ({
      variable: "media",
      effect: "roi",
      priors: Object.fromEntries(PRIORS.map((key, i) => [key, priors[i]])),
    })),
    kpi_value: 1,
  };
  return loadDataset(benchEngine, described, WEEKS_PER_YEAR);
}

test("a control or a channel pushed after the model is built drops the model and its runs", () => {
  for (const push of ["control", "channel"]) {
    const n = build();
    assert.ok(n > 0);
    assert.equal(call(engine, "mmm_quick", []).length, n);
    const series = push === "control" ? dataset.controls[0] : [...PRIORS.map(() => 1), ...dataset.spend[0], ...dataset.spend[0], ...new Array(T).fill(0)];
    writeInput(engine, series);
    assert.ok((push === "control" ? engine.mmm_push_control() : engine.mmm_push_channel(0, 0, 0)) > 0);
    assert.equal(engine.mmm_quick(), ERROR_INPUT);
    assert.equal(engine.mmm_fit(), ERROR_INPUT);
  }
});

test("the quick estimate is that of the engine called directly, bit for bit", () => {
  const n = build();
  assert.equal(n, buildInBench());
  const mode = call(engine, "mmm_quick", []);
  benchEngine.bench_quick(1);
  assert.equal(mode.length, n);
  for (let i = 0; i < n; i++) assert.equal(mode[i], benchEngine.bench_quick_theta(i));
  // And the reference's mode within the bound of the MoonBit test.
  const golden = readGolden("quick.json").weekly_3ch.theta;
  for (let i = 0; i < n; i++) assert.ok(Math.abs(mode[i] - golden[i]) <= 1e-3, `coordinate ${i}`);
});

test("channels of channels.json, with reach and frequency or a share, build the model of the engine called directly", () => {
  const described = readGolden("channels.json");
  // The default priors are those of a media channel and of a reach and frequency channel there.
  const byVariable = Object.fromEntries(described.weekly_mixed.channels.map((c) => [c.variable, c.priors]));
  assert.deepEqual(glue.defaultPriors(engine, "media"), byVariable.media);
  assert.deepEqual(glue.defaultPriors(engine, "reach_frequency"), byVariable.reach_frequency);
  const quickOf = (name, model) => {
    const n = buildDescribed(model);
    assert.equal(loadDataset(benchEngine, model.d, WEEKS_PER_YEAR), n);
    const mode = call(engine, "mmm_quick", []);
    benchEngine.bench_quick(1);
    assert.equal(mode.length, n);
    for (let i = 0; i < n; i++) assert.equal(mode[i], benchEngine.bench_quick_theta(i), `${name} coordinate ${i}`);
    return mode;
  };
  for (const name of ["weekly_mixed", "weekly_count"]) {
    const mode = quickOf(name, describedOf(name));
    assert.equal(mode.length, described[name].n_params, name);
    const golden = readGolden("quick_channels.json")[name].theta;
    mode.forEach((v, i) => assert.ok(Math.abs(v - golden[i]) <= 1e-3, `${name} coordinate ${i}`));
  }
  // Priors whose alpha_a and alpha_b, and ec_mu and ec_sd, differ reach the model each in its place.
  const model = describedOf("weekly_mixed");
  const steps = glue.priorSteps(engine);
  model.d.channels[0].priors = { ...model.d.channels[0].priors, ...steps.carryover.lasting, ...steps.saturation.late };
  quickOf("weekly_mixed with other priors", model);
});

test("a chain is that of the engine called directly, bit for bit, and its seed decides it", () => {
  const n = build();
  buildInBench();
  const [seed, chain, warmup, draws, accept] = [20261207, 2, 30, 12, 0.95];
  const run = (high, low, index) => {
    assert.equal(engine.mmm_chain_start(high, low, index, warmup, draws, accept), 0);
    assert.equal(engine.mmm_chain_draws(), ERROR_INPUT);
    let remaining = warmup + draws;
    while (remaining > 0) {
      const next = engine.mmm_chain_advance(7);
      assert.equal(next, Math.max(0, remaining - 7));
      remaining = next;
    }
    return readOutput(engine, engine.mmm_chain_draws());
  };
  const got = run(0, seed, chain);
  assert.equal(got.length, draws * n);
  benchEngine.bench_sampler_prepare(chain + 1, warmup, draws, accept, 0);
  benchEngine.bench_sampler_start(seed, chain);
  assert.equal(benchEngine.bench_sampler_advance(warmup + draws), 0);
  for (let d = 0; d < draws; d++) {
    for (let i = 0; i < n; i++) assert.equal(got[d * n + i], benchEngine.bench_sampler_draw(i, chain, d));
  }
  assert.equal(engine.mmm_chain_divergent(), benchEngine.bench_sampler_divergent(chain));
  assert.equal(engine.mmm_chain_step(), benchEngine.bench_sampler_step(chain));
  assert.deepEqual(run(0, seed, chain), got);
  assert.notDeepEqual(run(0, seed, chain + 1), got);
  // A seed's high half reaches the sampler: 2^32 + seed is another seed.
  assert.notDeepEqual(run(1, seed, chain), got);
  assert.equal(engine.mmm_chain_start(0, seed, chain, -1, draws, accept), ERROR_INPUT);
  assert.equal(engine.mmm_chain_start(0, seed, chain, warmup, 0, accept), ERROR_INPUT);
  assert.equal(engine.mmm_chain_start(0, seed, chain, warmup, draws, 1), ERROR_INPUT);
});

test("a seed's high half, the divergent transitions and the shortest run are those of the engine called directly", () => {
  const n = build();
  buildInBench();
  // Asks for more transitions than remain, which must stop at the end.
  const run = (high, low, chain, warmup, draws, accept) => {
    assert.equal(engine.mmm_chain_start(high, low, chain, warmup, draws, accept), 0);
    assert.equal(engine.mmm_chain_advance(warmup + draws + 5), 0);
    assert.equal(engine.mmm_chain_advance(1), 0);
    return { draws: readOutput(engine, engine.mmm_chain_draws()), divergent: engine.mmm_chain_divergent() };
  };
  const inBench = (seed, chain, warmup, draws, accept) => {
    benchEngine.bench_sampler_prepare(chain + 1, warmup, draws, accept, 0);
    benchEngine.bench_sampler_start(seed, chain);
    assert.equal(benchEngine.bench_sampler_advance(warmup + draws), 0);
    const out = [];
    for (let d = 0; d < draws; d++) for (let i = 0; i < n; i++) out.push(benchEngine.bench_sampler_draw(i, chain, d));
    return { draws: Float64Array.from(out), divergent: benchEngine.bench_sampler_divergent(chain) };
  };
  // The seed 2^32 + 7.
  assert.deepEqual(run(1, 7, 1, 20, 5, 0.8), inBench(2 ** 32 + 7, 1, 20, 5, 0.8));
  // A target acceptance so low that the adapted step diverges.
  const diverging = run(0, 3, 0, 10, 30, 0.05);
  assert.ok(diverging.divergent > 0);
  assert.deepEqual(diverging, inBench(3, 0, 10, 30, 0.05));
  // Chain 0, no warm-up and one draw.
  const shortest = run(0, 3, 0, 0, 1, 0.9);
  assert.equal(shortest.draws.length, n);
  assert.deepEqual(shortest, inBench(3, 0, 0, 1, 0.9));
  assert.equal(engine.mmm_chain_start(0, 3, -1, 0, 1, 0.9), ERROR_INPUT);
  assert.equal(engine.mmm_chain_start(0, 3, 0, 0, 1, 0), ERROR_INPUT);
});

const within = (got, want, tolerance) =>
  want === null ? Number.isNaN(got) : Math.abs(got - want) <= tolerance * (want === 0 ? 1 : Math.abs(want));

// Reads the summary mmm_summarise writes (FORMATS.md "Engine exports").
function readSummary(out, multipliers, T = dataset.kpi.length, C = dataset.spend.length) {
  let k = 0;
  const summary = () => ({ mean: out[k++], q05: out[k++], q50: out[k++], q95: out[k++] });
  const baseline = Array.from({ length: T }, summary);
  const contributions = Array.from({ length: C }, () => Array.from({ length: T }, summary));
  const channels = Array.from({ length: C }, () => ({
    contribution: summary(),
    roi: summary(),
    share: summary(),
    marginal_roi: summary(),
    response_curve: multipliers.map(summary),
  }));
  const run = { data_level: out[k++], points_per_effect: out[k++], divergent: out[k++], draws: out[k++], flags: out[k++] };
  run.kpi_like_controls = Array.from({ length: out[k++] }, () => out[k++]);
  const baseline_share = summary();
  run.media_history = out[k++];
  const reliability = Array.from({ length: C }, () => ({
    label: out[k++],
    flags: out[k++],
    contraction: out[k++],
    interval_ratio: out[k++],
    rhat: out[k++],
    ess_bulk: out[k++],
    active_periods: out[k++],
    variation: out[k++],
    max_correlation: out[k++],
    max_correlation_with: out[k++],
    points_per_effect: out[k++],
  }));
  assert.equal(k, out.length);
  return { baseline, contributions, channels, run, baseline_share, reliability };
}

test("the summary of the draws of results.json is results.json within 1e-10", () => {
  const golden = readGolden("results.json").weekly_3ch;
  pool(golden.draws);
  const n = golden.draws[0].length;
  const got = readSummary(call(engine, "mmm_summarise", golden.multipliers), golden.multipliers);
  const check = (s, want, at) => {
    for (const q of ["mean", "q05", "q50", "q95"]) assert.ok(within(s[q], at(want[q]), 1e-10), q);
  };
  got.baseline.forEach((s, t) => check(s, golden.baseline, (v) => v[t]));
  check(got.baseline_share, golden.baseline_share, (v) => v);
  // Positive here: the run takes no negative_baseline.
  assert.ok(got.baseline_share.q50 > 0);
  assert.equal(got.run.flags & flagWord(["negative_baseline"]), 0);
  got.contributions.forEach((series, i) => series.forEach((s, t) => check(s, golden.contributions, (v) => v[t][i])));
  got.channels.forEach((channel, i) => {
    for (const key of ["contribution", "roi", "share", "marginal_roi"]) check(channel[key], golden[key], (v) => v[i]);
    channel.response_curve.forEach((s, m) => check(s, golden.response_curves, (v) => v[i][m]));
  });
  assert.equal(got.run.draws, golden.draws.length);
  assert.equal(got.run.media_history, 0);
  assert.equal(engine.mmm_quick(), n);
});

const LEVELS = ["high", "medium", "low"];
const FLAGS = [
  "few_active_periods",
  "low_variation",
  "collinear",
  "reported_outcome",
  "no_search_volume",
  "prior_dominated",
  "wide_interval",
  "moderate_interval",
  "not_converged",
  "divergent_transitions",
  "many_divergent_transitions",
  "seasonal_overlap",
  "season_unchecked",
  "small_effect",
  "demand_harvesting",
  "reported_kpi",
  "negative_baseline",
  "trades_off",
  "kpi_like_control",
  "no_geo_variation",
];
const flagWord = (flags) => flags.reduce((word, flag) => word | (1 << FLAGS.indexOf(flag)), 0);
// MODEL.md "Reliability labels": LOW_FLAGS of the reference.
const LOW_FLAGS = ["prior_dominated", "wide_interval", "not_converged", "reported_outcome", "reported_kpi", "many_divergent_transitions", "negative_baseline", "seasonal_overlap", "season_unchecked", "small_effect", "kpi_like_control"];
const labelOf = (level, flags) => (level === "low" || flags.some((f) => LOW_FLAGS.includes(f)) ? "low" : flags.length > 0 ? "medium" : "high");

test("the flags of the engine are MODEL.md's, in the order of their bits", () => {
  assert.deepEqual(glue.FLAGS, FLAGS);
  assert.deepEqual(glue.INPUT_FLAGS, ["reported_outcome", "no_search_volume", "demand_harvesting", "reported_kpi"]);
  assert.equal(glue.flagWord(["no_search_volume", "reported_kpi"]), (1 << 4) | (1 << 15));
  assert.throws(() => glue.flagWord(["small_effect"]), RangeError);
});

test("a channel's flags from the inputs reach its label, and each one's level is MODEL.md's", () => {
  const [name, golden] = Object.entries(readGolden("reliability.json")).find(([, g]) => g.runs !== undefined);
  const base = describedOf(name);
  const C = golden.channels.length;
  const run = golden.runs[0];
  for (const extra of [["no_search_volume"], ["demand_harvesting"], ["reported_outcome"], ["reported_kpi"], ["demand_harvesting", "reported_kpi"]]) {
    const model = { ...base, d: { ...base.d, channels: base.d.channels.map((c, i) => ({ ...c, flags: i === 0 ? extra : [] })) } };
    const n = buildDescribed(model);
    golden.effect_draws.forEach((chain, c) => {
      writeInput(engine, chain.flatMap((effects) => [...effects, ...new Array(n - C).fill(0)]));
      assert.equal(engine.mmm_pool_chain(c === 0 ? run.divergent : 0), c + 1);
    });
    const got = readSummary(call(engine, "mmm_summarise", [1]), [1], model.d.kpi.length, C);
    got.reliability.forEach((r, i) => {
      const flags = [...(i === 0 ? extra : []), ...golden.data.channels[i].flags, ...golden.posterior[i].flags, ...golden.effect[i], ...run.flags];
      assert.equal(r.flags, flagWord(flags), `${extra} ${i}`);
      assert.equal(LEVELS[r.label], labelOf(golden.data.data_level, flags), `${extra} ${i}`);
    });
  }
  // A control that is the KPI again: every channel takes the flag of the run and is low, and the
  // summary names the control.
  {
    const kpi = base.d.kpi;
    const model = { ...base, d: { ...base.d, controls: [...base.d.controls, kpi.map((v, t) => 2 * v + (t % 3))] } };
    const n = buildDescribed(model);
    golden.effect_draws.forEach((chain, c) => {
      writeInput(engine, chain.flatMap((effects) => [...effects, ...new Array(n - C).fill(0)]));
      assert.equal(engine.mmm_pool_chain(c === 0 ? run.divergent : 0), c + 1);
    });
    const got = readSummary(call(engine, "mmm_summarise", [1]), [1], kpi.length, C);
    assert.equal(got.run.flags, flagWord([...run.flags, "kpi_like_control"]));
    assert.deepEqual(got.run.kpi_like_controls, [base.d.controls.length]);
    got.reliability.forEach((r) => assert.equal(LEVELS[r.label], "low"));
  }
  // The levels on their own: medium for the two that keep a channel from high, low for the others.
  assert.deepEqual(["no_search_volume", "demand_harvesting", "reported_outcome", "reported_kpi", "negative_baseline"].map((f) => labelOf("high", [f])), ["medium", "medium", "low", "low", "low"]);
});

test("the reliability of the effect draws of reliability.json is reliability.json within 1e-9, for each of its datasets", () => {
  for (const [name, golden] of Object.entries(readGolden("reliability.json"))) {
    checkReliability(name, golden);
  }
});

function checkReliability(name, golden) {
  const C = golden.channels.length;
  const model = describedOf(name);
  for (const run of golden.runs) {
    const n = buildDescribed(model);
    // The draws of the effects with the other coordinates at 0: reliability reads the effects only.
    golden.effect_draws.forEach((chain, c) => {
      writeInput(engine, chain.flatMap((effects) => [...effects, ...new Array(n - C).fill(0)]));
      // The divergent transitions of the run, all in its first chain.
      assert.equal(engine.mmm_pool_chain(c === 0 ? run.divergent : 0), c + 1);
    });
    const got = readSummary(call(engine, "mmm_summarise", [1]), [1], model.d.kpi.length, C);
    assert.equal(got.run.draws, run.draws);
    assert.equal(got.run.divergent, run.divergent);
    assert.equal(got.run.flags, flagWord(run.flags));
    assert.equal(LEVELS[got.run.data_level], golden.data.data_level);
    assert.equal(got.run.points_per_effect, golden.data.points_per_effect);
    got.reliability.forEach((r, i) => {
      const data = golden.data.channels[i];
      const posterior = golden.posterior[i];
      assert.equal(LEVELS[r.label], run.labels[i]);
      assert.equal(r.flags, flagWord([...data.flags, ...posterior.flags, ...golden.effect[i], ...run.flags]));
      for (const key of ["contraction", "interval_ratio", "rhat", "ess_bulk"]) {
        assert.ok(within(r[key], posterior[key], 1e-9), key);
      }
      assert.equal(r.active_periods, data.active_periods);
      assert.equal(r.max_correlation_with, data.max_correlation_with);
      for (const key of ["variation", "max_correlation"]) assert.ok(within(r[key], data[key], 1e-9), key);
    });
  }
}

test("the layers of the draws of layers.json are layers.json within 1e-10, and all advertising takes the lowest label of the channels with spend", () => {
  const golden = readGolden("layers.json");
  const pooled = golden.pooled_roi.weekly_3ch;
  const caseOf = (members) => pooled.cases.find((c) => JSON.stringify(c.members) === JSON.stringify(members));
  pool(pooled.draws);
  const summary = readSummary(call(engine, "mmm_summarise", [1]), [1]);
  const got = glue.layers(engine, [0, 1, 1], C);
  const check = (s, want) => ["mean", "q05", "q50", "q95"].forEach((q) => assert.ok(within(s[q], want[q], 1e-10), q));
  check(got.groups[0], caseOf([0]));
  check(got.groups[1], caseOf([1, 2]));
  check(got.all.roi, caseOf([0, 1, 2]));
  const lowest = Math.max(...summary.reliability.map((r) => r.label));
  assert.equal(got.all.label, LEVELS[lowest]);
  // No group: only all advertising, and no channel has a partner.
  const none = glue.layers(engine, [-1, -1, -1], C);
  assert.equal(none.groups.length, 0);
  check(none.all.roi, caseOf([0, 1, 2]));
  assert.ok(none.channels.every((c) => c.partner === -1 && Number.isNaN(c.correlation) && !c.trades_off));
});

test("the trade-offs of the effect draws of reliability.json are layers.json's: partners and flags identical, correlations within 1e-12", () => {
  const kept = readGolden("reliability.json");
  for (const t of readGolden("layers.json").trade_offs.filter((t) => t.name in kept)) {
    const golden = kept[t.name];
    const C = golden.channels.length;
    const n = buildDescribed(describedOf(t.name));
    golden.effect_draws.forEach((chain, c) => {
      writeInput(engine, chain.flatMap((effects) => [...effects, ...new Array(n - C).fill(0)]));
      assert.equal(engine.mmm_pool_chain(0), c + 1);
    });
    call(engine, "mmm_summarise", [1]);
    const got = glue.layers(engine, t.group_of, C);
    t.trade_offs.forEach((want, i) => {
      assert.equal(got.channels[i].partner, want.partner);
      assert.equal(got.channels[i].trades_off, want.trades_off);
      assert.ok(within(got.channels[i].correlation, want.correlation, 1e-12));
    });
  }
});

test("the layers need a summary of the draws pooled last, and a whole group from -1 below the number of channels for each channel", () => {
  pool(readGolden("layers.json").pooled_roi.weekly_3ch.draws);
  writeInput(engine, [0, 0, 0]);
  assert.equal(engine.mmm_layers(), ERROR_INPUT);
  call(engine, "mmm_summarise", [1]);
  for (const groups of [[0, 0], [0, 0, 0, 0], [0, 0.5, 0], [-2, 0, 0], [0, 0, 3], [0, NaN, 0]]) {
    writeInput(engine, groups);
    assert.equal(engine.mmm_layers(), ERROR_INPUT, JSON.stringify(groups));
  }
  writeInput(engine, [0, 0, 2]);
  assert.ok(engine.mmm_layers() > 0);
  // A chain pooled after the summary leaves it behind.
  writeInput(engine, readGolden("layers.json").pooled_roi.weekly_3ch.draws.flat());
  assert.equal(engine.mmm_pool_chain(0), 2);
  writeInput(engine, [0, 0, 0]);
  assert.equal(engine.mmm_layers(), ERROR_INPUT);
});

const closeSummary = (s, want, at, tolerance) =>
  ["mean", "q05", "q50", "q95"].every((q) => within(s[q], at(want[q]), tolerance));

test("reallocation over the draws of reallocation.json is reallocation.json: steps identical, values within 1e-10", () => {
  const golden = readGolden("reallocation.json").weekly_3ch;
  pool(golden.draws);
  assert.deepEqual(glue.defaultReallocation(engine), { range: 0.3, steps: 1000 });
  for (const want of golden.cases) {
    const found = glue.reallocate(engine, C, { budget: want.budget_asked ?? null, lower: want.lower ?? null, upper: want.upper ?? null });
    assert.ok(within(found.budget, want.budget, 1e-12));
    found.channels.forEach((c, i) => {
      assert.ok(within(c.spend_before, want.spend_before[i], 1e-12));
      assert.ok(within(c.spend_after, want.spend_after[i], 1e-12));
      assert.equal(c.steps, want.steps_taken[i]);
      for (const key of ["contribution_before", "contribution_after", "roi_after"]) {
        assert.ok(closeSummary(c[key], want[key], (v) => v[i], 1e-10), key);
      }
    });
    assert.ok(closeSummary(found.total_before, want.total_before, (v) => v, 1e-10));
    assert.ok(closeSummary(found.total_after, want.total_after, (v) => v, 1e-10));
    // The uplift is a difference of two close totals: its tolerance is relative to them.
    assert.ok(Math.abs(found.uplift.mean - want.uplift.mean) <= 1e-10 * Math.abs(want.total_before.mean));
  }
  assert.throws(() => glue.reallocate(engine, C, { steps: 0 }), { name: "EngineError", code: "plan" });
  assert.throws(() => glue.reallocate(engine, C, { budget: -1 }), { name: "EngineError", code: "plan" });
  assert.throws(() => glue.reallocate(engine, C, { lower: [1, 1, 1], upper: [0.5, 0.5, 0.5] }), { code: "plan" });
  assert.throws(() => glue.reallocate(engine, C, { lower: [1, 1, 1] }), RangeError);
  writeInput(engine, [1, 1]);
  assert.equal(engine.mmm_reallocate(NaN, 1000), ERROR_INPUT);
});

test("a next move from the draws and plans of next_move.json is next_move.json within 1e-9", () => {
  const golden = readGolden("next_move.json");
  const entry = golden.datasets.weekly_3ch;
  pool(entry.draws);
  const K = dataset.controls.length;
  const H = entry.future_base.length;
  for (const want of entry.cases) {
    const found = glue.nextMove(engine, K, C, {
      horizon: H,
      controls: new Array(K).fill(null),
      media: Array.from({ length: C }, (_, i) => want.media.map((row) => row[i])),
      seed: entry.seed,
    });
    found.ratio.forEach((r, i) => assert.ok(within(r, want.ratio[i], 1e-9)));
    assert.ok(within(found.effective_draws, want.effective_draws, 1e-9));
    assert.equal(found.draws, want.draws);
    // 200 draws: the effective draws decide the flag; 156 weeks of data: the form stays.
    const few = want.effective_draws < golden.ess_share * want.draws;
    assert.deepEqual(found.flags, few ? ["few_effective_draws"] : []);
    assert.equal(found.cap, few ? "medium" : "high");
  }
  const plan = { horizon: 1, controls: new Array(K).fill(null), media: new Array(C).fill([0]), seed: 1 };
  assert.throws(() => glue.nextMove(engine, K, C, { ...plan, media: [[0]] }), RangeError);
  assert.throws(() => glue.nextMove(engine, K, C, { ...plan, media: new Array(C).fill([-1]) }), { code: "plan" });
  assert.throws(() => glue.nextMove(engine, K, C, { ...plan, seed: -1 }), RangeError);
  writeInput(engine, [0]);
  assert.equal(engine.mmm_next_move(1, 0, 0), ERROR_INPUT);
  writeInput(engine, [...new Array(K).fill([0, 0]).flat(), ...new Array(2 * C).fill(0)]);
  assert.equal(engine.mmm_next_move(0, 0, 0), ERROR_INPUT);
});

test("a next move's flags reach the glue in their bits: few effective draws over a long plan, a form that changes over data under a year", () => {
  const entry = readGolden("next_move.json").datasets.weekly_3ch;
  const K = dataset.controls.length;
  const plan = (horizon, scale) => ({
    horizon,
    controls: new Array(K).fill(null),
    media: Array.from({ length: C }, (_, i) => new Array(horizon).fill(scale * dataset.spend[i][T - 1])),
    seed: entry.seed,
  });
  pool(entry.draws);
  const long = glue.nextMove(engine, K, C, plan(520, 3));
  assert.ok(long.effective_draws < 0.4 * long.draws);
  assert.deepEqual(long.flags, ["few_effective_draws"]);
  assert.equal(long.cap, "medium");
  // 40 weeks of data and a plan of 12 bring the data to a year.
  pool(entry.draws, 40);
  const year = glue.nextMove(engine, K, C, plan(12, 1));
  assert.ok(year.flags.includes("form_changes"));
  assert.equal(year.cap, "low");
  // A plan of no period is refused even when its input has the length it would have.
  writeInput(engine, new Array(K).fill(0));
  assert.equal(engine.mmm_next_move(0, 0, 0), ERROR_INPUT);
});

test("the trade-offs of the effect draws made to trade off reach the glue", () => {
  const golden = readGolden("layers.json");
  for (const t of golden.trade_offs.filter((t) => t.name === "made_to_trade_off")) {
    const C = t.group_of.length;
    const n = buildDescribed(describedOf("weekly_mixed"));
    t.effect.forEach((chain, c) => {
      writeInput(engine, chain.flatMap((effects) => [...effects, ...new Array(n - C).fill(0)]));
      assert.equal(engine.mmm_pool_chain(0), c + 1);
    });
    call(engine, "mmm_summarise", [1]);
    const got = glue.layers(engine, t.group_of, C);
    t.trade_offs.forEach((want, i) => {
      assert.equal(got.channels[i].partner, want.partner);
      assert.equal(got.channels[i].trades_off, want.trades_off);
    });
  }
  assert.ok(golden.trade_offs.some((t) => t.name === "made_to_trade_off" && t.trade_offs.some((x) => x.trades_off)));
});

test("a forecast from the draws and plans of forecast.json is forecast.json within 1e-10", () => {
  const golden = readGolden("forecast.json").weekly_3ch;
  pool(golden.draws);
  const K = dataset.controls.length;
  for (const want of golden.cases) {
    const H = want.future_base.length;
    const found = glue.forecast(engine, K, C, {
      horizon: H,
      controls: Array.from({ length: K }, (_, j) => (want.controls_future ? want.controls_future[j] : null)),
      media: Array.from({ length: C }, (_, i) => golden.media.map((row) => row[i])),
      noiseSeed: want.noise_seed ?? null,
    });
    assert.deepEqual(found.assumed, Array.from({ length: K }, (_, j) => want.assumed.includes(j)));
    const tolerance = 1e-10;
    found.baseline.forEach((s, h) => assert.ok(closeSummary(s, want.baseline, (v) => v[h], tolerance)));
    found.contributions.forEach((series, i) =>
      series.forEach((s, h) => assert.ok(closeSummary(s, want.contributions, (v) => v[h][i], tolerance))),
    );
    found.expected.forEach((s, h) => assert.ok(closeSummary(s, want.expected, (v) => v[h], tolerance)));
    found.channel_totals.forEach((s, i) => assert.ok(closeSummary(s, want.channel_totals, (v) => v[i], tolerance)));
    assert.ok(closeSummary(found.uplift, want.uplift, (v) => v, tolerance));
    assert.ok(closeSummary(found.expected_total, want.expected_total, (v) => v, tolerance));
    if (want.noise_seed === undefined) {
      assert.equal(found.predicted, null);
      assert.equal(found.predicted_total, null);
    } else {
      found.predicted.forEach((s, h) => assert.ok(closeSummary(s, want.predicted, (v) => v[h], tolerance)));
      assert.ok(closeSummary(found.predicted_total, want.predicted_total, (v) => v, tolerance));
    }
  }
  // Without a seed the engine writes NaN for the predicted KPI.
  writeInput(engine, [0, 0, ...new Array(2 * C).fill(0)]);
  assert.ok(Array.from(readOutput(engine, engine.mmm_forecast(1, 0, 0, 0)).slice(-8)).every(Number.isNaN));
  // A plan of the wrong length, a negative planned value, no period.
  const plan = { horizon: 1, controls: [null], media: new Array(C).fill([0]) };
  assert.throws(() => glue.forecast(engine, K, C, { ...plan, media: [[0]] }), RangeError);
  assert.throws(() => glue.forecast(engine, K, C, { ...plan, controls: [[1, 2]] }), RangeError);
  assert.throws(() => glue.forecast(engine, K, C, { ...plan, media: new Array(C).fill([-1]) }), { code: "plan" });
  writeInput(engine, [0]);
  assert.equal(engine.mmm_forecast(1, 0, 0, 0), ERROR_INPUT);
  writeInput(engine, [0, 0, ...new Array(2 * C).fill(0)]);
  assert.equal(engine.mmm_forecast(1, 2, 0, 0), ERROR_INPUT);
  assert.equal(engine.mmm_forecast(0, 0, 0, 0), ERROR_INPUT);
  // A control's marker that is neither 0 nor 1.
  for (const marker of [2, 0.5, NaN]) {
    writeInput(engine, [marker, 0, ...new Array(2 * C).fill(0)]);
    assert.equal(engine.mmm_forecast(1, 0, 0, 0), ERROR_INPUT);
  }
  // A horizon for which the input's length, 7 H + 1 here, wraps to 0 in 32 bits.
  writeInput(engine, []);
  assert.equal(engine.mmm_forecast(1227133513, 0, 0, 0), ERROR_INPUT);
});

test("a forecast reads each control's plan and each channel's frequency from its own place in the input", () => {
  // Pools the quick estimate of a described model as its only draw.
  const poolMode = (model) => {
    buildDescribed(model);
    writeInput(engine, call(engine, "mmm_quick", []));
    assert.equal(engine.mmm_pool_chain(0), 1);
  };
  const H = 3;
  // weekly_3ch with a second control: the first assumed at its mean, the second planned.
  const two = describedOf("weekly_3ch");
  two.d.controls = [...two.d.controls, two.d.controls[0].toReversed()];
  poolMode(two);
  const media = two.d.spend.map((series) => series.slice(-H));
  const withSecond = (planned) => glue.forecast(engine, 2, C, { horizon: H, controls: [null, planned], media });
  // Its first value is not 1, which the flag before it is.
  const planned = withSecond([3, 0, 1]);
  assert.deepEqual(planned.assumed, [true, false]);
  assert.notDeepEqual(withSecond([0, 1, 0]).baseline, planned.baseline);
  // weekly_mixed: video has reach and frequency, and a channel's contributions are its own.
  const mixed = describedOf("weekly_mixed");
  poolMode(mixed);
  const M = mixed.d.channels.length;
  const video = mixed.d.channels.findIndex((c) => c.variable === "reach_frequency");
  const plan = (media, frequency) =>
    glue.forecast(engine, mixed.d.controls.length, M, { horizon: H, controls: [null], media, frequency }).contributions[video];
  // Video on air throughout the plan, at its highest reach and frequency.
  const highest = (series) => new Array(H).fill(Math.max(...series));
  const reach = mixed.d.media.map((series, i) => (i === video ? highest(series) : series.slice(-H)));
  const frequency = mixed.d.frequency.map((series, i) => (i === video ? highest(series) : null));
  const base = plan(reach, frequency);
  const otherMedia = reach.map((series, i) => (i === video ? series : series.map((v) => 2 * v + 1)));
  assert.deepEqual(plan(otherMedia, frequency), base);
  const otherFrequency = frequency.map((series) => (series === null ? null : series.map((v) => v + 1)));
  assert.notDeepEqual(plan(reach, otherFrequency), base);
});

test("the fit and the holdout of fit.json, in the sample and on the periods held out, within 1e-10", () => {
  const golden = readGolden("fit.json").weekly_3ch;
  const metrics = (found, want) => {
    for (const key of ["r2", "mape", "mape_excluded", "wmape"]) assert.ok(within(found[key], want[key], 1e-10), key);
  };
  pool(golden.draws);
  const found = glue.fit(engine, T);
  assert.equal(found.fitted.length, T);
  golden.fitted.forEach((v, t) => assert.ok(within(found.fitted[t], v, 1e-10)));
  metrics(found.metrics, golden.in_sample);
  // The holdout: refit on the earlier periods, given what happened in the rest.
  const H = glue.holdoutLength(engine, T);
  assert.equal(H, golden.holdout.length);
  const n = T - H;
  pool(golden.holdout.draws, n);
  const tail = (series) => series.slice(n);
  const actual = { kpi: tail(dataset.kpi), controls: dataset.controls.map(tail), channels: dataset.spend.map((x) => ({ media: tail(x) })) };
  const expected = glue.heldOut(engine, actual);
  assert.equal(expected.length, H);
  // For a national model it is the mean of the forecast whose plan is those periods.
  const forecast = glue.forecast(engine, dataset.controls.length, C, { horizon: H, controls: actual.controls, media: dataset.spend.map(tail) });
  assert.deepEqual(Array.from(expected), forecast.expected.map((s) => s.mean));
  expected.forEach((v, h) => assert.ok(within(v, golden.holdout.fitted[h], 1e-10)));
  metrics(glue.fitMetrics(engine, tail(dataset.kpi), expected), golden.holdout.metrics);
  assert.throws(() => glue.heldOut(engine, { ...actual, controls: [] }), { code: "input" });
  assert.throws(() => glue.heldOut(engine, { ...actual, channels: actual.channels.map(() => ({ media: tail(dataset.kpi).map(() => -1) })) }), { code: "plan" });
  assert.equal(engine.mmm_held_out(0), ERROR_INPUT);
  assert.throws(() => glue.holdoutLength(engine, 0), { code: "input" });
  writeInput(engine, [1, 2, 3]);
  assert.equal(engine.mmm_fit_metrics(), ERROR_INPUT);
});

test("inputs it cannot use are refused with an error code, and nothing is computed without a model", () => {
  engine.mmm_reset();
  assert.equal(engine.mmm_quick(), ERROR_INPUT);
  assert.equal(engine.mmm_chain_advance(1), ERROR_INPUT);
  assert.equal(engine.mmm_chain_divergent(), ERROR_INPUT);
  assert.ok(Number.isNaN(engine.mmm_chain_step()));
  writeInput(engine, [1]);
  assert.equal(engine.mmm_summarise(), ERROR_INPUT);
  assert.equal(engine.mmm_reallocate(NaN, 1000), ERROR_INPUT);
  assert.equal(engine.mmm_forecast(1, 0, 0, 0), ERROR_INPUT);
  assert.equal(engine.mmm_fit(), ERROR_INPUT);
  assert.equal(engine.mmm_pool_chain(0), ERROR_INPUT);
  assert.equal(engine.mmm_push_control(), ERROR_INPUT);
  assert.equal(engine.mmm_build(4, 2, 52, 8, 5, 0, 0, -1, 1), ERROR_INPUT);
  assert.equal(engine.mmm_input(-1), -1);
  assert.equal(engine.mmm_input(2 ** 30), -1);
  // A control or a channel of the wrong length.
  writeInput(engine, dataset.kpi);
  engine.mmm_set_kpi();
  writeInput(engine, dataset.kpi.slice(1));
  assert.equal(engine.mmm_push_control(), ERROR_INPUT);
  const priors = call(engine, "mmm_default_priors", [], 0);
  writeInput(engine, [...priors, ...dataset.spend[0], ...dataset.spend[0]]);
  assert.equal(engine.mmm_push_channel(0, 0), ERROR_INPUT);
  writeInput(engine, [...priors, ...dataset.spend[0], ...dataset.spend[0], ...zeros]);
  assert.equal(engine.mmm_push_channel(2, 0), ERROR_INPUT);
  // A flag word with a bit that is not a flag from the inputs.
  assert.equal(engine.mmm_push_channel(0, 0, 1 << 0), ERROR_INPUT);
  assert.equal(engine.mmm_push_channel(0, 0, 1 << 16), ERROR_INPUT);
  assert.equal(engine.mmm_push_channel(0, 0, -1), ERROR_INPUT);
  assert.equal(engine.mmm_push_channel(0, 0), 1);
  // More knots than periods, then a channel that never spends.
  assert.equal(engine.mmm_build(T + 1, 2, 52, 8, 5, 0, 0, -1, 1), ERROR_KNOTS);
  // More seasonal columns than periods, refused before anything is allocated.
  assert.equal(engine.mmm_build(1, Math.floor(T / 2) + 1, 52, 8, 5, 0, 0, -1, 1), ERROR_KNOTS);
  assert.equal(engine.mmm_build(1, 1e9, 52, 8, 5, 0, 0, -1, 1), ERROR_KNOTS);
  writeInput(engine, dataset.kpi);
  engine.mmm_set_kpi();
  writeInput(engine, [...priors, ...zeros, ...zeros, ...zeros]);
  engine.mmm_push_channel(0, 0);
  assert.equal(engine.mmm_build(4, 2, 52, 8, 5, 0, 0, -1, 1), ERROR_SCALE);
  // Draws that would not fit the input they come back through, and more transitions than an Int32.
  const n = build();
  assert.equal(engine.mmm_chain_start(0, 1, 0, 0, Math.floor(MAX_INPUT_BYTES / 8 / n) + 1, 0.9), ERROR_INPUT);
  assert.equal(engine.mmm_chain_start(0, 1, 0, 2 ** 31 - 1, 1, 0.9), ERROR_INPUT);
  assert.equal(engine.mmm_chain_start(0, 1, 0, 2 ** 31 - 2, 1, 0.9), 0);
  // A model without draws: nothing to summarise, reallocate, forecast or fit.
  writeInput(engine, [1]);
  assert.equal(engine.mmm_summarise(), ERROR_INPUT);
  writeInput(engine, []);
  assert.equal(engine.mmm_reallocate(NaN, 1000), ERROR_INPUT);
  writeInput(engine, [0, 0, ...new Array(2 * C).fill(0)]);
  assert.equal(engine.mmm_forecast(1, 0, 0, 0), ERROR_INPUT);
  assert.equal(engine.mmm_fit(), ERROR_INPUT);
  // No draws, and a first chain that is not whole draws.
  writeInput(engine, []);
  assert.equal(engine.mmm_pool_chain(0), ERROR_INPUT);
  writeInput(engine, new Array(n + 1).fill(0));
  assert.equal(engine.mmm_pool_chain(0), ERROR_INPUT);
  writeInput(engine, new Array(2 * n).fill(0));
  assert.equal(engine.mmm_pool_chain(0), 1);
  writeInput(engine, new Array(3 * n).fill(0));
  assert.equal(engine.mmm_pool_chain(0), ERROR_INPUT);
  writeInput(engine, new Array(n + 1).fill(0));
  assert.equal(engine.mmm_pool_chain(0), ERROR_INPUT);
  assert.equal(engine.mmm_pool_chain(-1), ERROR_INPUT);
});

test("data that cannot be modelled and channels that do not fit it have their own error codes", () => {
  const priors = [...call(engine, "mmm_default_priors", [], 0)];
  // Builds the KPI of weekly_3ch with one channel, spending as its first, with one thing changed.
  const buildWith = ({
    kpi = dataset.kpi,
    spend = dataset.spend[0],
    channelPriors = priors,
    maxLag = 8,
    kpiValue = 1,
    seasonSd = 5,
    seasonPower = 0,
    groupRho = 0,
    firstWeekday = -1,
  }) => {
    writeInput(engine, kpi);
    engine.mmm_set_kpi();
    writeInput(engine, [...channelPriors, ...spend, ...spend, ...zeros]);
    assert.equal(engine.mmm_push_channel(0, 0), 1);
    return engine.mmm_build(4, 2, 52, maxLag, seasonSd, seasonPower, groupRho, firstWeekday, kpiValue);
  };
  assert.ok(buildWith({}) > 0);
  // The weekday columns add six coefficients.
  assert.equal(buildWith({ firstWeekday: 3 }), buildWith({}) + 6);
  assert.equal(buildWith({ kpi: dataset.kpi.map((v, t) => (t === 3 ? NaN : v)) }), ERROR_DATA);
  assert.equal(buildWith({ spend: dataset.spend[0].map((v, t) => (t === 2 ? -1 : v)) }), ERROR_DATA);
  assert.equal(buildWith({ maxLag: -1 }), ERROR_DATA);
  assert.equal(buildWith({ kpiValue: 0 }), ERROR_DATA);
  assert.ok(buildWith({ seasonSd: 0.5, seasonPower: 1 }) > 0);
  assert.equal(buildWith({ seasonSd: 0 }), ERROR_DATA);
  assert.equal(buildWith({ seasonSd: Infinity }), ERROR_DATA);
  assert.equal(buildWith({ seasonPower: -1 }), ERROR_DATA);
  assert.ok(buildWith({ seasonSd: NaN, seasonPower: NaN, groupRho: NaN }) > 0);
  assert.ok(buildWith({ groupRho: 0.5 }) > 0);
  assert.equal(buildWith({ groupRho: 1 }), ERROR_DATA);
  assert.equal(buildWith({ groupRho: -0.1 }), ERROR_DATA);
  assert.equal(buildWith({ channelPriors: priors.map((v, i) => (i === 1 ? -1 : v)) }), ERROR_CHANNEL);
  // A day of the week of the first period out of range.
  for (const day of [-2, 7]) assert.equal(buildWith({ firstWeekday: day }), ERROR_KNOTS);
  // No channel: the baseline alone (MODEL.md "No channels"), its 4 knots, 4 seasonal columns and sigma.
  writeInput(engine, dataset.kpi);
  engine.mmm_set_kpi();
  assert.equal(engine.mmm_build(4, 2, 52, 8, 5, 0, 0, -1, 1), 9);
});

test("a year, a baseline or a plan too long to compute is refused, not trapped on", () => {
  const years = [Infinity, NaN, 2e9, 2 ** 30];
  for (const year of years) {
    writeInput(engine, dataset.kpi);
    assert.equal(engine.mmm_recurring_peaks(year), ERROR_INPUT);
    assert.equal(engine.mmm_calendar_share(year), ERROR_INPUT);
    assert.equal(engine.mmm_default_config(T, year), ERROR_INPUT);
    writeInput(engine, []);
    assert.equal(engine.mmm_check_windows(800, 14, year), ERROR_INPUT);
    assert.equal(engine.mmm_event_label(730, year, 0), ERROR_INPUT);
    build();
    assert.equal(engine.mmm_build(4, 2, year, 8, 5, 0, 0, -1, 1), ERROR_INPUT);
  }
  // The longest year accepted has no season to read in the data.
  const n = build();
  assert.equal(engine.mmm_build(FIXTURE.n_knots, FIXTURE.fourier_order, 2 ** 30 - 1, 8, 5, 0, 0, -1, 1), n);
  writeInput(engine, new Array(n).fill(0));
  engine.mmm_pool_chain(0);
  writeInput(engine, [1]);
  assert.ok(engine.mmm_summarise() > 0);

  // 50,000 periods with a knot each: n_times * n_knots is past an Int32.
  writeInput(engine, Array.from({ length: 50_000 }, (_, t) => t % 7));
  engine.mmm_set_kpi();
  assert.equal(engine.mmm_build(50_000, 0, 52, 0, 5, 0, 0, -1, 1), ERROR_KNOTS);
  assert.equal(engine.mmm_build(1, 25_000, 52, 0, 5, 0, 0, -1, 1), ERROR_KNOTS);

  // A plan of a model without controls and channels has no values that would bound its horizon.
  writeInput(engine, dataset.kpi);
  engine.mmm_set_kpi();
  const p = engine.mmm_build(1, 0, 52, 0, 5, 0, 0, -1, 1);
  writeInput(engine, new Array(p).fill(0));
  engine.mmm_pool_chain(0);
  for (const horizon of [2e9, 2 ** 31 - 1]) {
    writeInput(engine, []);
    assert.equal(engine.mmm_forecast(horizon, 0, 0, 0), ERROR_INPUT);
    assert.equal(engine.mmm_next_move(horizon, 0, 0), ERROR_INPUT);
    writeInput(engine, [0, 1]);
    assert.equal(engine.mmm_event_effect(horizon, 1, 0, 0), ERROR_INPUT);
  }
  writeInput(engine, []);
  assert.ok(engine.mmm_forecast(1000, 0, 0, 0) > 0);
});

test("what the glue fills in for a model that does not say is the engine's default", () => {
  const { first_weekday, ...config } = glue.defaultConfig(engine, T, WEEKS_PER_YEAR);
  const channel = { variable: "media", effect: "roi", spend: dataset.spend[0], media: dataset.spend[0], frequency: null };
  const model = { kpi: dataset.kpi, controls: [], channels: [channel], periodsPerYear: WEEKS_PER_YEAR, config };
  const quickOf = (m) => {
    glue.build(engine, m);
    return glue.quick(engine);
  };
  const mode = quickOf(model);
  assert.deepEqual(mode, quickOf({ ...model, config: { ...config, first_weekday } }));
  // Without a value per unit the KPI is in currency: the ROI is the contribution over the spend.
  const [{ contribution, roi }] = glue.summarise(engine, [{ draws: mode, divergent: 0 }], [1], T, 1).channels;
  const spend = dataset.spend[0].reduce((a, b) => a + b, 0);
  assert.ok(within(roi.mean, contribution.mean / spend, 1e-12));
});

test("groups of media are set after the channels, and their prior moves the quick estimate", () => {
  const n = build();
  const config = FIXTURE;
  const rebuild = (rho) => engine.mmm_build(config.n_knots, config.fourier_order, config.period, config.max_lag, 5, 0, rho, -1, 1);
  const plain = call(engine, "mmm_quick", []);
  writeInput(engine, [0, 0, -1]);
  assert.equal(engine.mmm_set_groups(), 3);
  assert.equal(rebuild(0), n);
  assert.deepEqual(call(engine, "mmm_quick", []), plain);
  assert.equal(rebuild(0.8), n);
  const pooled = call(engine, "mmm_quick", []);
  assert.notDeepEqual(pooled, plain);
  // The two media of the group move toward each other; the third keeps its own prior.
  assert.ok(Math.abs(pooled[0] - pooled[1]) < Math.abs(plain[0] - plain[1]));
  // Groups that are not one whole number from -1 per channel are refused, and none clears them.
  for (const bad of [[0, 0], [0, -2, 0], [0, 0.5, 0], [0, NaN, 0], [0, 2147483647, 0]]) {
    writeInput(engine, bad);
    assert.equal(engine.mmm_set_groups(), ERROR_INPUT);
  }
  writeInput(engine, []);
  assert.equal(engine.mmm_set_groups(), 0);
  assert.equal(rebuild(0.8), n);
  assert.deepEqual(call(engine, "mmm_quick", []), plain);
});

test("the smallest arguments an export accepts are accepted, one less is refused", () => {
  const priors = [...call(engine, "mmm_default_priors", [], 0)];
  // Nothing is pushed before a KPI, even series as short as its absence.
  engine.mmm_reset();
  writeInput(engine, []);
  assert.equal(engine.mmm_push_control(), ERROR_INPUT);
  writeInput(engine, priors);
  assert.equal(engine.mmm_push_channel(0, 0), ERROR_INPUT);
  // One period: a control and a channel are taken, and its constant KPI cannot be scaled.
  writeInput(engine, [5]);
  assert.equal(engine.mmm_set_kpi(), 1);
  writeInput(engine, [1]);
  assert.equal(engine.mmm_push_control(), 1);
  writeInput(engine, [...priors, 1, 1, 0]);
  assert.equal(engine.mmm_push_channel(0, 2), ERROR_INPUT);
  assert.equal(engine.mmm_push_channel(0, 0), 1);
  assert.equal(engine.mmm_build(1, 0, 52, 0, 5, 0, 0, -1, 1), ERROR_SCALE);
  // One knot and no seasonality build; no knot, a negative order and a period of 0 do not.
  const n = build();
  const config = FIXTURE;
  const buildAs = (knots, order, period) => engine.mmm_build(knots, order, period, config.max_lag, 5, 0, 0, -1, 1);
  assert.equal(buildAs(1, config.fourier_order, config.period), n - config.n_knots + 1);
  assert.equal(buildAs(config.n_knots, 0, config.period), n - 2 * config.fourier_order);
  assert.equal(buildAs(0, config.fourier_order, config.period), ERROR_INPUT);
  assert.equal(buildAs(config.n_knots, -1, config.period), ERROR_INPUT);
  assert.equal(buildAs(config.n_knots, config.fourier_order, 0), ERROR_INPUT);
  // A default config for one period, and for one period a year.
  assert.equal(engine.mmm_default_config(1, WEEKS_PER_YEAR), 8);
  assert.equal(engine.mmm_default_config(T, 1), 8);
  // Fit metrics of one period; a holdout of one period.
  assert.deepEqual(Array.from(call(engine, "mmm_fit_metrics", [2, 1])).slice(1), [0.5, 0, 0.5]);
  writeInput(engine, []);
  assert.equal(engine.mmm_fit_metrics(), ERROR_INPUT);
  assert.throws(() => glue.fitMetrics(engine, [1, 2], [1]), RangeError);
  assert.equal(engine.mmm_holdout_length(1), 1);
  // A horizon of 0 periods, its plan as long as the controls' flags.
  pool([new Array(n).fill(0)]);
  writeInput(engine, new Array(dataset.controls.length).fill(0));
  assert.equal(engine.mmm_forecast(0, 0, 0, 0), ERROR_INPUT);
});

test("a model of days without channels runs, summarises and forecasts with its weekday columns", () => {
  const golden = readGolden("daily.json");
  const d = golden.dataset;
  const model = { kpi: d.kpi, controls: [], channels: [], periodsPerYear: 365.25, config: d.config };
  const n = glue.build(engine, model);
  assert.equal(n, golden.models.no_channels.n_params);
  const chains = [0, 1].map((chain) => glue.chain(engine, { seed: 3, chain, warmup: 60, draws: 60, targetAccept: 0.9 }));
  glue.build(engine, model);
  const results = glue.summarise(engine, chains, [1], d.kpi.length, 0);
  assert.deepEqual(results.channels, []);
  assert.equal(results.baseline.length, d.kpi.length);
  glue.build(engine, model);
  glue.pool(engine, chains);
  const found = glue.forecast(engine, 0, 0, { horizon: 7, controls: [], media: [], noiseSeed: 5 });
  assert.equal(found.channel_totals.length, 0);
  assert.ok(found.predicted_total.q05 < found.predicted_total.q95);
  // Saturday and Sunday: the weekday shape continues into the forecast.
  const days = found.expected.map((s) => s.q50);
  assert.equal(days.length, 7);
  assert.ok(days.every(Number.isFinite));
});

test("a model's firstWeekday gives the weekday columns when its config does not say", () => {
  const golden = readGolden("daily.json");
  const d = golden.dataset;
  const { first_weekday, ...config } = d.config;
  const model = { kpi: d.kpi, controls: [], channels: [], periodsPerYear: 365.25, config };
  const without = glue.build(engine, model);
  assert.equal(glue.build(engine, { ...model, firstWeekday: first_weekday }), without + 6);
  // The config, when it says, wins.
  assert.equal(glue.build(engine, { ...model, config: { ...config, first_weekday: -1 }, firstWeekday: first_weekday }), without);
});

test("the evaluation of an event, its check windows and its label match event.json", () => {
  const golden = readGolden("event.json");
  const d = readGolden("daily.json").dataset;
  const model = { kpi: d.kpi, controls: [], channels: [{ variable: "media", effect: "roi", spend: d.spend, media: d.spend, frequency: null }], periodsPerYear: 365.25, config: d.config };
  glue.build(engine, model);
  writeInput(engine, golden.draws.flat());
  assert.equal(engine.mmm_pool_chain(0), 1);
  const found = glue.eventEffect(engine, 0, 1, { horizon: golden.actual.length, controls: [], media: [golden.media], actual: golden.actual, segments: golden.segments, seed: golden.noise_seed });
  const close = (a, b) => assert.ok(Math.abs(a - b) <= 1e-10 * Math.max(1, Math.abs(b)), `${a} vs ${b}`);
  found.forEach((got, j) => {
    const want = golden.segments_found[j];
    assert.deepEqual([got.first, got.periods], [want.first, want.periods]);
    close(got.actual, want.actual);
    for (const key of ["baseline", "multiplier", "uplift"]) for (const stat of ["mean", "q05", "q50", "q95"]) close(got[key][stat], want[key][stat]);
  });
  // A segment outside the plan, and an actual KPI with a number that is not finite.
  assert.throws(() => glue.eventEffect(engine, 0, 1, { horizon: golden.actual.length, controls: [], media: [golden.media], actual: golden.actual, segments: [[20, 5]], seed: 1 }), /plan/);
  assert.throws(() => glue.eventEffect(engine, 0, 1, { horizon: golden.actual.length, controls: [], media: [golden.media], actual: golden.actual.map((v, i) => (i === 2 ? NaN : v)), segments: [[0, 2]], seed: 1 }), /plan/);
  assert.throws(() => glue.eventEffect(engine, 0, 1, { horizon: golden.actual.length, controls: [], media: [golden.media], actual: golden.actual.slice(1), segments: [[0, 2]], seed: 1 }), RangeError);
  for (const c of golden.check_windows) {
    if (c.length < 1) continue;
    assert.deepEqual(glue.checkWindows(engine, c.start, c.length, c.declared, 365.25), c.starts);
  }
  assert.throws(() => glue.checkWindows(engine, 730, 0, [], 365.25), /plan/);
  // A start before the data, and a declared period of a number that is not whole, are refused as input.
  writeInput(engine, []);
  assert.equal(engine.mmm_check_windows(-1, 14, 365.25), ERROR_INPUT);
  writeInput(engine, [1.5, 3]);
  assert.equal(engine.mmm_check_windows(730, 14, 365.25), ERROR_INPUT);
  // The pace of a series is its mean over the days the rule takes before the start.
  const series = Array.from({ length: 100 }, (_, i) => i + 1);
  assert.equal(glue.eventPace(engine, series, 60), series.slice(4, 60).reduce((a, b) => a + b, 0) / 56);
  assert.equal(glue.eventPace(engine, series, 0), 0);
  writeInput(engine, series);
  assert.equal(engine.mmm_event_pace(-1), ERROR_INPUT);
  for (const c of golden.labels) {
    assert.deepEqual(glue.eventLabel(engine, c.n_times, 365.25, c.checks, c.kpi_like), { label: c.label, flags: c.flags, off: c.off });
  }
  writeInput(engine, [1]);
  assert.equal(engine.mmm_event_label(730, 365.25, 0), ERROR_INPUT);
  assert.equal(engine.mmm_check_windows(730, 14, 365.25), ERROR_INPUT);
  // The smallest inputs that are accepted, and the first that are not.
  const day = { horizon: 1, controls: [], media: [[golden.media[0]]], actual: [golden.actual[0]], seed: 1 };
  const [one] = glue.eventEffect(engine, 0, 1, { ...day, segments: [[0, 1]] });
  assert.deepEqual([one.first, one.days, one.actual], [0, 1, golden.actual[0]]);
  writeInput(engine, [golden.media[0], golden.media[0], golden.actual[0]]);
  assert.equal(engine.mmm_event_effect(1, 0, 0, 1), ERROR_INPUT);
  writeInput(engine, [0, 1]);
  assert.equal(engine.mmm_event_effect(0, 1, 0, 1), ERROR_INPUT);
  assert.deepEqual(glue.checkWindows(engine, 0, 14, [], 365.25), []);
  assert.deepEqual(glue.checkWindows(engine, 10, 2, [], 1), [8, 6, 4, 2]);
  writeInput(engine, []);
  assert.equal(engine.mmm_check_windows(10, 2, 0.5), ERROR_INPUT);
  assert.deepEqual(glue.eventLabel(engine, 0, 365.25, []).label, "low");
  assert.deepEqual(glue.eventLabel(engine, 5, 1, [[0.95, 1.05]]), { label: "high", flags: [], off: 0 });
  writeInput(engine, []);
  assert.equal(engine.mmm_event_label(-1, 365.25, 0), ERROR_INPUT);
  assert.equal(engine.mmm_event_label(5, 0.5, 0), ERROR_INPUT);
  assert.equal(engine.mmm_event_label(5, 1, 2), ERROR_INPUT);
  assert.deepEqual(glue.eventLabel(engine, 5, 1, [[0.95, 1.05]], true), { label: "low", flags: ["kpi_like_control"], off: 0 });
  // A declared period is a pair of whole numbers that an Int32 holds.
  assert.deepEqual(glue.checkWindows(engine, 800, 14, [[2147483647, 1], [-2147483648, 1]], 365.25), [786, 772, 758, 744]);
  for (const v of [2147483648, -2147483649]) {
    writeInput(engine, [v, 1]);
    assert.equal(engine.mmm_check_windows(800, 14, 365.25), ERROR_INPUT);
  }
});

test("an event of several periods, channels and a control reads the forecast of the same plan and seed", () => {
  const golden = readGolden("forecast.json").weekly_3ch;
  pool(golden.draws);
  const K = dataset.controls.length;
  const H = 4;
  const plan = { horizon: H, controls: dataset.controls.map((x) => x.slice(0, H)), media: Array.from({ length: C }, (_, i) => golden.media.slice(0, H).map((row) => row[i])) };
  // Both halves of the seed count.
  const seed = 5 * 2 ** 32 + 7;
  const actual = dataset.kpi.slice(0, H);
  const [whole] = glue.eventEffect(engine, K, C, { ...plan, actual, segments: [[0, H]], seed });
  assert.deepEqual(whole.baseline, glue.forecast(engine, K, C, { ...plan, noiseSeed: seed }).predicted_total);
  assert.notDeepEqual(whole.baseline, glue.forecast(engine, K, C, { ...plan, noiseSeed: 7 }).predicted_total);
});

test("the results over spans match spans.json, and spans outside the data are refused", () => {
  const golden = readGolden("spans.json").weekly_3ch;
  pool(golden.draws);
  const found = glue.spans(engine, C, golden.spans.map((s) => [s.first, s.periods]));
  const close = (a, b) => assert.ok((Number.isNaN(a) && b === null) || Math.abs(a - b) <= 1e-10 * Math.max(1, Math.abs(b)), `${a} vs ${b}`);
  found.forEach((got, j) => {
    const want = golden.spans[j];
    assert.deepEqual([got.first, got.periods], [want.first, want.periods]);
    close(got.kpi, want.kpi);
    for (const stat of ["mean", "q05", "q50", "q95"]) {
      close(got.baseline[stat], want.baseline[stat]);
      got.channels.forEach((c, i) => {
        for (const key of ["contribution", "activity", "roi", "share"]) close(c[key][stat], want[key][stat][i]);
      });
    }
  });
  assert.throws(() => glue.spans(engine, C, [[T - 2, 3]]), /plan/);
  writeInput(engine, []);
  assert.equal(engine.mmm_spans(), ERROR_INPUT);
});

test("the response curves over periods match period_curves.json, and bad sets are refused", () => {
  const golden = readGolden("period_curves.json").weekly_3ch;
  pool(golden.draws);
  const close = (a, b) => assert.ok((Number.isNaN(a) && b === null) || Math.abs(a - b) <= 1e-10 * Math.max(1, Math.abs(b)), `${a} vs ${b}`);
  for (const set of golden.sets) {
    const found = glue.periodCurves(engine, set.periods, golden.multipliers);
    assert.deepEqual(found.map((c) => c.channel), set.channels.map((c) => c.channel), set.name);
    found.forEach((got, j) => {
      const want = set.channels[j];
      close(got.spend, want.spend);
      close(got.boundary, want.boundary);
      golden.multipliers.forEach((_, k) => {
        for (const stat of ["mean", "q05", "q50", "q95"]) {
          close(got.curve[k][stat], want.curve[stat][k]);
          close(got.marginal[k][stat], want.marginal[stat][k]);
        }
      });
    });
  }
  for (const tr of golden.trials) {
    const found = glue.periodTrial(engine, tr.periods, tr.multipliers);
    assert.deepEqual(found.channels.map((c) => c.channel), tr.channels.map((c) => c.channel));
    found.channels.forEach((got, j) => {
      const want = tr.channels[j];
      assert.equal(got.multiplier, want.multiplier);
      for (const key of ["curve", "change", "marginal"]) for (const stat of ["mean", "q05", "q50", "q95"]) close(got[key][stat], want[key][stat]);
    });
    for (const stat of ["mean", "q05", "q50", "q95"]) close(found.total[stat], tr.total[stat]);
    found.channels.forEach((got, j) => {
      close(got.spend, tr.channels[j].spend);
      close(got.boundary, tr.channels[j].boundary);
    });
    close(found.spend, tr.spend);
    close(found.tried, tr.tried);
  }
  assert.throws(() => glue.periodTrial(engine, [0], [1, 1, -1]), /plan/);
  writeInput(engine, [0, 1, 1]);
  assert.equal(engine.mmm_period_trial(1), ERROR_INPUT);
  // A set of no periods is refused as a plan, by both; no multiplier leaves what the set is.
  assert.throws(() => glue.periodTrial(engine, [], [1, 1, 1]), /plan/);
  assert.throws(() => glue.periodCurves(engine, [], [1]), /plan/);
  const bare = glue.periodCurves(engine, [0, 1], []);
  assert.deepEqual(bare, glue.periodCurves(engine, [0, 1], [1]).map((c) => ({ ...c, curve: [], marginal: [] })));
  assert.throws(() => glue.periodCurves(engine, [T], [1]), /plan/);
  assert.throws(() => glue.periodCurves(engine, [0], [-1]), /plan/);
  writeInput(engine, [0.5, 1]);
  assert.equal(engine.mmm_period_curves(1), ERROR_INPUT);
  assert.equal(engine.mmm_period_curves(3), ERROR_INPUT);
  assert.equal(engine.mmm_period_curves(-1), ERROR_INPUT);
});

test("the correlations of the controls with the KPI are controls.json within 1e-12", () => {
  const golden = readGolden("controls.json");
  for (const c of golden.cases) {
    const got = glue.controlCorrelations(engine, c.kpi, c.controls);
    assert.equal(got.length, c.controls.length);
    got.forEach((g, k) => assert.ok(within(g.correlation, c.correlations[k], 1e-12), `${c.name} ${k}`));
    assert.deepEqual(got.flatMap((g, k) => (g.kpiLike ? [k] : [])), c.kpi_like);
  }
  assert.deepEqual(glue.controlCorrelations(engine, [1, 2, 3], []), []);
  writeInput(engine, [1, 2, 3, 4, 5]);
  assert.equal(engine.mmm_control_correlations(2), ERROR_INPUT);
  writeInput(engine, [1]);
  assert.equal(engine.mmm_control_correlations(1), ERROR_INPUT);
  writeInput(engine, [1, 2]);
  assert.equal(engine.mmm_control_correlations(3), ERROR_INPUT);
  // Two periods, the fewest.
  assert.ok(Math.abs(glue.controlCorrelations(engine, [1, 2], [[2, 1]])[0].correlation + 1) <= 1e-12);
  // The KPI alone: no control, nothing written.
  writeInput(engine, [1, 2, 3]);
  assert.equal(engine.mmm_control_correlations(3), 0);
});

// geo_small as buildGeo takes it: the dataset of its files with the baseline of its goldens.
function geoSmall() {
  const description = readGolden("geo.json").geo_small;
  const d = readGeoDataset("geo_small", description);
  return {
    d,
    model: {
      kpi: d.kpi,
      population: d.population,
      controls: d.controls,
      channels: d.channels.map((c, i) => ({ ...c, spend: d.spend[i], media: d.media[i], frequency: d.frequency[i] })),
      periodsPerYear: WEEKS_PER_YEAR,
      config: fixtureConfig(d.kpi[0].length, WEEKS_PER_YEAR),
      kpiValue: d.kpi_value,
    },
  };
}

test("a geo model built through the glue is that of the engine called directly: quick estimate and chain bit for bit", () => {
  const { d, model } = geoSmall();
  const n = glue.buildGeo(engine, model);
  assert.equal(n, readGolden("geo.json").geo_small.n_params);
  assert.equal(loadDataset(benchEngine, d, WEEKS_PER_YEAR), n);
  const mode = glue.quick(engine);
  benchEngine.bench_quick(1);
  assert.equal(mode.length, n);
  for (let i = 0; i < n; i++) assert.equal(mode[i], benchEngine.bench_quick_theta(i), `coordinate ${i}`);
  // And the reference's mode within the bound of the MoonBit test.
  readGolden("quick_geo.json").geo_small.theta.forEach((v, i) => assert.ok(Math.abs(mode[i] - v) <= 1e-2, `coordinate ${i}`));
  const [seed, chain, warmup, draws, accept] = [20261205, 1, 20, 8, 0.99];
  const got = glue.chain(engine, { seed, chain, warmup, draws, targetAccept: accept });
  assert.equal(got.draws.length, draws * n);
  benchEngine.bench_sampler_prepare(chain + 1, warmup, draws, accept, 0);
  benchEngine.bench_sampler_start(seed, chain);
  assert.equal(benchEngine.bench_sampler_advance(warmup + draws), 0);
  for (let k = 0; k < draws; k++) {
    for (let i = 0; i < n; i++) assert.equal(got.draws[k * n + i], benchEngine.bench_sampler_draw(i, chain, k));
  }
  assert.equal(got.divergent, benchEngine.bench_sampler_divergent(chain));
  assert.equal(got.step, benchEngine.bench_sampler_step(chain));
});

// The series of the country: the sum over the geos in each period, or a national series itself.
const nationalSeries = (series) =>
  typeof series[0] === "number" ? Array.from(series) : series[0].map((_, t) => series.reduce((sum, row) => sum + row[t], 0));

// Builds geo_small through the glue and pools the draws of its entry of geo_results.json.
function poolGeo() {
  const { d, model } = geoSmall();
  const golden = readGolden("geo_results.json").geo_small;
  const n = glue.buildGeo(engine, model);
  glue.pool(engine, [{ draws: golden.draws.flat(), divergent: 0 }]);
  return { d, golden, n, T: d.kpi[0].length, C: d.channels.length, K: d.controls.length };
}

test("the results of a geo model over the draws of geo_results.json are geo_results.json within 1e-10", () => {
  const { golden, T, C } = poolGeo();
  const same = (got, want, at, what) => assert.ok(closeSummary(got, want, at, 1e-10), what);
  const found = glue.summarise(engine, [], golden.multipliers, T, C);
  const want = golden.results;
  found.baseline.forEach((s, t) => same(s, want.baseline, (v) => v[t], `baseline ${t}`));
  found.contributions.forEach((series, i) => series.forEach((s, t) => same(s, want.contributions, (v) => v[t][i], `contribution ${i} ${t}`)));
  same(found.baseline_share, want.baseline_share, (v) => v, "baseline share");
  found.channels.forEach((c, i) => {
    for (const key of ["contribution", "roi", "share", "marginal_roi"]) same(c[key], want[key], (v) => v[i], `${key} ${i}`);
    c.response_curve.forEach((s, k) => same(s, want.response_curves, (v) => v[i][k], `curve ${i} ${k}`));
  });

  const layers = glue.layers(engine, [0, 1, 0], C);
  golden.pooled_roi.forEach(({ members, roi }) => same(members.length === C ? layers.all.roi : layers.groups[0], roi, (v) => v, `pooled ${members}`));

  glue.spans(engine, C, golden.spans.map((s) => [s.first, s.periods])).forEach((got, j) => {
    const span = golden.spans[j];
    assert.ok(within(got.kpi, span.kpi, 1e-12) && got.spend.every((v, i) => within(v, span.spend[i], 1e-12)));
    same(got.baseline, span.baseline, (v) => v, `span ${j}`);
    got.channels.forEach((c, i) => {
      for (const key of ["contribution", "activity", "roi", "share"]) same(c[key], span[key], (v) => v[i], `span ${j} ${key} ${i}`);
    });
  });

  for (const set of golden.period_sets) {
    glue.periodCurves(engine, set.periods, golden.period_multipliers).forEach((got, j) => {
      const curve = set.channels[j];
      assert.equal(got.channel, curve.channel);
      assert.ok(within(got.spend, curve.spend, 1e-12) && within(got.boundary, curve.boundary, 1e-12));
      got.curve.forEach((s, k) => same(s, curve.curve, (v) => v[k], `${set.name} curve`));
      got.marginal.forEach((s, k) => same(s, curve.marginal, (v) => v[k], `${set.name} marginal`));
    });
    const trial = glue.periodTrial(engine, set.periods, set.trial.multipliers);
    trial.channels.forEach((got, j) => {
      for (const key of ["curve", "change", "marginal"]) same(got[key], set.trial.channels[j][key], (v) => v, `${set.name} trial ${key}`);
    });
    same(trial.total, set.trial.total, (v) => v, `${set.name} trial`);
  }

  for (const want of golden.reallocation) {
    const got = glue.reallocate(engine, C, { budget: want.budget_asked, lower: want.lower, upper: want.upper });
    assert.deepEqual(got.channels.map((c) => c.steps), want.steps_taken);
    got.channels.forEach((c, i) => {
      assert.ok(within(c.spend_after, want.spend_after[i], 1e-12));
      for (const key of ["contribution_before", "contribution_after", "roi_after"]) same(c[key], want[key], (v) => v[i], `${want.name} ${key} ${i}`);
    });
    same(got.uplift, want.uplift, (v) => v, `${want.name} uplift`);
  }

  const fit = glue.fit(engine, T);
  fit.fitted.forEach((v, t) => assert.ok(within(v, golden.fit.fitted[t], 1e-10)));
  for (const key of ["r2", "mape", "wmape"]) assert.ok(within(fit.metrics[key], golden.fit.in_sample[key], 1e-10), key);
});

test("a plan of a geo model is the country's: the forecasts of geo_results.json, and what is refused", () => {
  const { golden, C, K } = poolGeo();
  const columns = (rows) => Array.from({ length: C }, (_, i) => rows.map((row) => row[i]));
  const planOf = (want) => ({ horizon: want.media.length, controls: want.controls_future, media: columns(want.media), frequency: columns(want.frequency) });
  for (const want of golden.forecast) {
    const got = glue.forecast(engine, K, C, { ...planOf(want), noiseSeed: want.noise_seed });
    assert.deepEqual(got.assumed, want.controls_future.map((_, k) => want.assumed.includes(k)));
    const same = (s, key, at) => assert.ok(closeSummary(s, want[key], at, 1e-10), `${want.name} ${key}`);
    got.baseline.forEach((s, h) => same(s, "baseline", (v) => v[h]));
    got.contributions.forEach((series, i) => series.forEach((s, h) => same(s, "contributions", (v) => v[h][i])));
    got.expected.forEach((s, h) => same(s, "expected", (v) => v[h]));
    got.channel_totals.forEach((s, i) => same(s, "channel_totals", (v) => v[i]));
    same(got.uplift, "uplift", (v) => v);
    same(got.expected_total, "expected_total", (v) => v);
    if (want.noise_seed === null) assert.equal(got.predicted, null);
    else {
      got.predicted.forEach((s, h) => same(s, "predicted", (v) => v[h]));
      same(got.predicted_total, "predicted_total", (v) => v);
    }
  }
  const plan = planOf(golden.forecast[0]);
  const H = plan.horizon;
  // A control with a series per geo cannot be planned for the country (geo_small's first control).
  assert.throws(() => glue.forecast(engine, K, C, { ...plan, controls: [new Array(H).fill(15), null] }), { code: "plan" });
  // The next move and the evaluation of an event are of a national model.
  assert.throws(() => glue.nextMove(engine, K, C, { ...plan, seed: 1 }), { code: "input" });
  assert.throws(() => glue.eventEffect(engine, K, C, { ...plan, actual: new Array(H).fill(1), segments: [[0, H]], seed: 1 }), { code: "input" });
});

test("the held-out periods of geo_results.json from what each geo had in them, within 1e-10", () => {
  const { d, model } = geoSmall();
  const { holdout } = readGolden("geo_results.json").geo_small.fit;
  const n = model.kpi[0].length - holdout.length;
  const cut = (series, from, to) => (series === null ? null : glue.isPerGeo(series) ? series.map((row) => row.slice(from, to)) : series.slice(from, to));
  const part = (from, to) => ({
    ...model,
    kpi: cut(model.kpi, from, to),
    controls: model.controls.map((x) => cut(x, from, to)),
    channels: model.channels.map((c) => ({ ...c, spend: cut(c.spend, from, to), media: cut(c.media, from, to), frequency: cut(c.frequency, from, to) })),
  });
  glue.buildGeo(engine, part(0, n));
  writeInput(engine, holdout.draws.flat());
  assert.equal(engine.mmm_pool_chain(0), 1);
  const actual = part(n);
  glue.heldOut(engine, actual).forEach((v, h) => assert.ok(within(v, holdout.fitted[h], 1e-10), `period ${h}`));
  assert.throws(() => glue.heldOut(engine, { ...actual, controls: [d.controls[0].map((row) => row.slice(0, 3))] }), RangeError);
});

test("a control of a geo model that is a mean is averaged by population where the labels read it", () => {
  const { model } = geoSmall();
  const country = nationalSeries(model.kpi);
  const people = model.population.reduce((a, b) => a + b, 0);
  // Per geo the KPI of the country but for noise that cancels in the average by population, not in the sum.
  const noise = country.map((v, t) => (t % 3 === 0 ? 5 : -2) * v);
  const [first, second] = model.population;
  const own = model.population.map((_, g) => country.map((v, t) => v + (g === 0 ? noise[t] / first : g === 1 ? -noise[t] / second : 0) * people));
  const found = (options) => {
    const n = glue.buildGeo(engine, { ...model, controls: [own], ...options });
    const chains = [{ draws: new Float64Array(4 * n), divergent: 0 }];
    return glue.summarise(engine, chains, [1], country.length, model.channels.length).run.kpi_like_controls;
  };
  assert.deepEqual(found({ controlsMean: [true] }), [0]);
  assert.deepEqual(found({}), []);
  assert.throws(() => glue.buildGeo(engine, { ...model, controlsPerCapita: [true], controlsMean: [true] }), RangeError);
});

test("a geo model runs from its series to its summary, whose reliability reads the country's series and what the geos add", () => {
  const { d, model } = geoSmall();
  const T = d.kpi[0].length;
  const C = d.channels.length;
  const flagged = { ...model, channels: model.channels.map((c, i) => ({ ...c, flags: i === 0 ? ["no_search_volume"] : [] })) };
  const n = glue.buildGeo(engine, flagged);
  const settings = { seed: 20261222, warmup: 20, draws: 6, targetAccept: 0.9 };
  const chains = [0, 1].map((chain) => glue.chain(engine, { ...settings, chain }));
  const found = glue.summarise(engine, chains, [1], T, C);
  // Each mean over the draws: baseline plus contributions is the fit, and a channel's periods add up.
  const { fitted } = glue.fit(engine, T);
  for (let t = 0; t < T; t++) {
    const sum = found.contributions.reduce((v, series) => v + series[t].mean, found.baseline[t].mean);
    assert.ok(within(fitted[t], sum, 1e-12));
  }
  found.channels.forEach((c, i) => {
    const total = found.contributions[i].reduce((v, s) => v + s.mean, 0);
    assert.ok(within(c.contribution.mean, total, 1e-12) && within(c.response_curve[0].mean, total, 1e-12));
    // The ROI is the draws' first coordinates, exp(log_roi).
    const rois = chains.flatMap(({ draws }) => Array.from({ length: settings.draws }, (_, k) => Math.exp(draws[k * n + i])));
    assert.ok(within(c.roi.mean, rois.reduce((a, b) => a + b) / rois.length, 1e-12));
  });

  // The points of each channel, those of the country for the national one, and the run's the most.
  const golden = readGolden("geo_results.json").geo_small.data_flags;
  found.channels.forEach((c, i) => assert.ok(within(c.reliability.points_per_effect, golden.channels[i].points_per_effect, 1e-9)));
  const columns = model.config.n_knots + 2 * model.config.fourier_order + d.controls.length;
  assert.equal(found.channels[2].reliability.points_per_effect, T / (C + columns));
  assert.equal(found.run.points_per_effect, Math.max(...found.channels.map((c) => c.reliability.points_per_effect)));
  assert.equal(found.run.data_level, golden.data_level);
  assert.deepEqual(found.channels.map((c) => c.reliability.flags.includes("no_geo_variation")), [false, false, true]);
  assert.equal(found.run.draws, 2 * settings.draws);
  const kpi = nationalSeries(d.kpi);
  const kpiLike = glue.controlCorrelations(engine, kpi, d.controls.map(nationalSeries)).flatMap((c, k) => (c.kpiLike ? [k] : []));
  assert.deepEqual(found.run.kpi_like_controls, kpiLike);
  // The rules of the inputs, read by a national model of the country's series.
  const country = { ...flagged, kpi, controls: d.controls.map(nationalSeries) };
  country.channels = flagged.channels.map((c) => ({ ...c, spend: nationalSeries(c.spend), media: nationalSeries(c.media), frequency: null }));
  const p = glue.build(engine, country);
  const national = glue.summarise(engine, [{ draws: new Float64Array(4 * p), divergent: 0 }], [1], T, C);
  const fromInputs = ["few_active_periods", "low_variation", "collinear", "no_search_volume", "seasonal_overlap", "season_unchecked"];
  found.channels.forEach(({ reliability: got }, i) => {
    const want = national.channels[i].reliability;
    for (const key of ["active_periods", "variation", "max_correlation", "max_correlation_with"]) assert.equal(got[key], want[key], `${key} ${i}`);
    const kept = (flags) => flags.filter((f) => fromInputs.includes(f));
    assert.deepEqual(kept(got.flags), kept(want.flags));
    // Twelve draws have not converged, which makes any label low.
    assert.ok(got.flags.includes("not_converged") && got.label === "low");
  });
  assert.ok(found.channels[0].reliability.flags.includes("no_search_volume"));
});

test("the exports after a run refuse a geo model's inputs of the wrong length, and a model that is gone", () => {
  const { d, golden, n, T, C } = poolGeo();
  // Draws of another length, or of another number than the chain pooled before.
  writeInput(engine, golden.draws.flat().slice(1));
  assert.equal(engine.mmm_pool_chain(0), ERROR_INPUT);
  writeInput(engine, golden.draws[0]);
  assert.equal(engine.mmm_pool_chain(0), ERROR_INPUT);
  writeInput(engine, golden.draws.flat());
  assert.equal(engine.mmm_pool_chain(-1), ERROR_INPUT);
  // The layers need the summary's labels, and one group per channel.
  writeInput(engine, new Array(C).fill(-1));
  assert.equal(engine.mmm_layers(), ERROR_INPUT);
  glue.summarise(engine, [], [1], T, C);
  writeInput(engine, new Array(C + 1).fill(-1));
  assert.equal(engine.mmm_layers(), ERROR_INPUT);
  // A span and a set count the periods of a geo, not the values of every geo.
  assert.throws(() => glue.spans(engine, C, [[T, 1]]), { code: "plan" });
  assert.throws(() => glue.periodCurves(engine, [T], [1]), { code: "plan" });
  assert.throws(() => glue.periodTrial(engine, [0], new Array(C + 1).fill(1)), { code: "input" });
  writeInput(engine, new Array(2 * C - 1).fill(1));
  assert.equal(engine.mmm_reallocate(NaN, 10), ERROR_INPUT);
  writeInput(engine, new Array(5).fill(0));
  assert.equal(engine.mmm_forecast(1, 0, 0, 0), ERROR_INPUT);
  assert.equal(n, golden.draws[0].length);
  // A series pushed after the build drops the model and its draws.
  writeInput(engine, d.population);
  assert.equal(engine.mmm_set_population(), d.population.length);
  writeInput(engine, [1]);
  assert.equal(engine.mmm_summarise(), ERROR_INPUT);
  assert.equal(engine.mmm_fit(), ERROR_INPUT);
});

test("a geo dataset's inputs are checked against its geos and periods, and its data errors have their codes", () => {
  const { model } = geoSmall();
  const G = model.kpi.length;
  const T = model.kpi[0].length;
  const kpi = model.kpi.flatMap((row) => row);
  const priors = call(engine, "mmm_default_priors", [], 0);
  const c = FIXTURE;
  const buildPushed = () =>
    engine.mmm_build(c.n_knots, c.fourier_order, c.period, c.max_lag, c.season_sd, c.season_power, c.group_rho, -1, 1);
  // One geo is the national model; more than MAX_GEOS, or rows that do not divide the input, are refused.
  writeInput(engine, kpi.slice(0, T));
  assert.equal(engine.mmm_set_geo_kpi(1), ERROR_INPUT);
  writeInput(engine, kpi);
  assert.equal(engine.mmm_set_geo_kpi(51), ERROR_INPUT);
  writeInput(engine, kpi.slice(1));
  assert.equal(engine.mmm_set_geo_kpi(G), ERROR_INPUT);
  // Nothing is taken before a geo KPI.
  writeInput(engine, model.population);
  assert.equal(engine.mmm_set_population(), ERROR_INPUT);
  writeInput(engine, kpi);
  assert.equal(engine.mmm_set_geo_kpi(G), T);
  writeInput(engine, model.population.slice(1));
  assert.equal(engine.mmm_set_population(), ERROR_INPUT);
  // A control or channel of the length of the other kind, or a national flag not 0 or 1.
  writeInput(engine, kpi);
  assert.equal(engine.mmm_push_geo_control(1), ERROR_INPUT);
  writeInput(engine, kpi.slice(0, T));
  assert.equal(engine.mmm_push_geo_control(0), ERROR_INPUT);
  assert.equal(engine.mmm_push_geo_control(2), ERROR_INPUT);
  const spend = model.channels[0].spend.flatMap((row) => Array.from(row));
  writeInput(engine, [...priors, ...spend, ...spend, ...spend.map(() => 0)]);
  assert.equal(engine.mmm_push_geo_channel(0, 0, 0, 1), ERROR_INPUT);
  writeInput(engine, [...priors, ...spend, ...spend, ...spend.map(() => 0)]);
  assert.equal(engine.mmm_push_geo_channel(2, 0, 0, 0), ERROR_INPUT);
  writeInput(engine, [...priors, ...spend, ...spend, ...spend.map(() => 0)]);
  assert.equal(engine.mmm_push_geo_channel(0, 0, 0, 0), 1);
  // A national channel is not pushed into a geo dataset, nor a geo channel into a national one.
  writeInput(engine, [...priors, ...spend.slice(0, T), ...spend.slice(0, T), ...spend.slice(0, T).map(() => 0)]);
  assert.equal(engine.mmm_push_channel(0, 0, 0), ERROR_INPUT);
  // No population yet, then one that is not positive.
  assert.equal(buildPushed(), ERROR_INPUT);
  writeInput(engine, [...model.population.slice(1), -1]);
  assert.equal(engine.mmm_set_population(), G);
  assert.equal(buildPushed(), ERROR_DATA);
  writeInput(engine, model.population);
  assert.equal(engine.mmm_set_population(), G);
  assert.ok(buildPushed() > 0);
  // The glue refuses a channel whose series are not all national or all per geo, or rows of another length.
  const mixed = { ...model, channels: [{ ...model.channels[0], media: model.channels[2].spend }] };
  assert.throws(() => glue.buildGeo(engine, mixed), RangeError);
  const short = { ...model, controls: [model.controls[0].map((row) => row.slice(1))] };
  assert.throws(() => glue.buildGeo(engine, short), RangeError);
  // A national KPI starts a new dataset and forgets the geo one.
  writeInput(engine, dataset.kpi);
  assert.equal(engine.mmm_set_kpi(), dataset.kpi.length);
  assert.equal(engine.mmm_quick(), ERROR_INPUT);
});

// A dataset of history.json as the glue takes it: its first weeks lose their KPI and their media
// comes before it, and the first control of geos is per capita.
function withHistory(name) {
  const golden = readGolden("history.json")[name];
  const n = golden.weeks_before;
  const geo = golden.per_capita.length > 0;
  const d = geo ? readGeoDataset(name, readGolden(name === "geo_small" ? "geo.json" : "geo_results.json")[name]) : describedOf(name).d;
  const rows = (series, f) => (typeof series[0] === "number" ? f(series) : series.map(f));
  const kept = (series) => rows(series, (row) => Array.from(row).slice(n));
  const before = (series) => rows(series, (row) => Array.from(row).slice(0, n));
  return {
    golden,
    model: {
      kpi: kept(d.kpi),
      ...(geo ? { population: d.population, controlsPerCapita: golden.per_capita } : {}),
      controls: d.controls.map(kept),
      channels: d.channels.map((c, i) => ({
        ...c,
        spend: kept(d.spend[i]),
        media: kept(d.media[i]),
        frequency: kept(d.frequency[i]),
        mediaHistory: before(d.media[i]),
        frequencyHistory: before(d.frequency[i]),
      })),
      periodsPerYear: WEEKS_PER_YEAR,
      config: { ...fixtureConfig(d.kpi.length, WEEKS_PER_YEAR), ...golden.config },
      kpiValue: d.kpi_value,
    },
  };
}

const buildAny = (model) => (model.population ? glue.buildGeo(engine, model) : glue.build(engine, model));

test("models with media before the KPI are those of history.json: the quick estimate, the results within 1e-10 and the inputs' flags", () => {
  for (const name of ["weekly_3ch", "weekly_mixed", "geo_small"]) {
    const { golden, model } = withHistory(name);
    buildAny(model);
    glue.quick(engine).forEach((v, i) => assert.ok(Math.abs(v - golden.quick.theta[i]) <= (model.population ? 1e-2 : 1e-3), `${name} ${i}`));
    const T = nationalSeries(model.kpi).length;
    const C = model.channels.length;
    const found = glue.summarise(engine, [{ draws: golden.draws.flat(), divergent: 0 }], golden.multipliers, T, C);
    assert.equal(found.run.media_history, golden.history);
    const same = (got, want, at) => assert.ok(closeSummary(got, want, at, 1e-10), name);
    const want = golden.results;
    found.contributions.forEach((series, i) => series.forEach((s, t) => same(s, want.contributions, (v) => v[t][i])));
    found.channels.forEach((c, i) => {
      for (const key of ["contribution", "roi", "share", "marginal_roi"]) same(c[key], want[key], (v) => v[i]);
      c.response_curve.forEach((s, k) => same(s, want.response_curves, (v) => v[i][k]));
      // The flags from the inputs read the periods of the KPI only.
      if (golden.data_flags) assert.equal(c.reliability.active_periods, golden.data_flags.channels[i].active_periods);
      else assert.equal(c.reliability.active_periods, model.channels[i].media.filter((v) => v > 0).length);
    });
  }
});

test("a channel with less media before the KPI than another has zeros in front of it", () => {
  const { model } = withHistory("weekly_mixed");
  const quickWith = (histories) => {
    glue.build(engine, { ...model, channels: model.channels.map((c, i) => ({ ...c, ...histories(c, i) })) });
    return glue.quick(engine);
  };
  const last = (series) => series.slice(-2);
  const short = quickWith((c, i) => (i === 0 ? { mediaHistory: last(c.mediaHistory), frequencyHistory: last(c.frequencyHistory) } : {}));
  const filled = (series) => series.map((v, t) => (t < series.length - 2 ? 0 : v));
  assert.deepEqual(short, quickWith((c, i) => (i === 0 ? { mediaHistory: filled(c.mediaHistory), frequencyHistory: filled(c.frequencyHistory) } : {})));
  const none = quickWith(() => ({ mediaHistory: undefined, frequencyHistory: undefined }));
  assert.notDeepEqual(short, none);
  assert.deepEqual(quickWith((c) => ({ mediaHistory: c.mediaHistory.map(() => 0), frequencyHistory: null })), none);
});

test("media before the KPI of another length than a channel's before it, or of other rows, is refused", () => {
  const priors = call(engine, "mmm_default_priors", [], 0);
  const push = (history, length = history) => {
    const media = [...new Array(length).fill(1), ...dataset.spend[0]];
    writeInput(engine, [...priors, ...dataset.spend[0], ...media, ...media.map(() => 0)]);
    return engine.mmm_push_channel(0, 0, 0, history);
  };
  writeInput(engine, dataset.kpi);
  engine.mmm_set_kpi();
  assert.equal(push(-1, 0), ERROR_INPUT);
  assert.equal(push(2, 3), ERROR_INPUT);
  assert.equal(push(2), 1);
  assert.equal(push(3), ERROR_INPUT);
  assert.equal(push(2), 2);
  // A new dataset takes its own.
  writeInput(engine, dataset.kpi);
  engine.mmm_set_kpi();
  assert.equal(push(3), 1);
  const { model } = withHistory("geo_small");
  const rows = { ...model, channels: model.channels.map((c, i) => (i === 0 ? { ...c, mediaHistory: c.mediaHistory.slice(1) } : c)) };
  assert.throws(() => glue.buildGeo(engine, rows), RangeError);
});

test("a control is per capita only with a series per geo", () => {
  const { model } = withHistory("geo_small");
  const refused = (controlsPerCapita) => {
    assert.throws(() => glue.buildGeo(engine, { ...model, controlsPerCapita }), (e) => e.code === "national_per_capita");
  };
  refused([false, true]);
  refused([true, true]);
  const quickWith = (controlsPerCapita) => {
    glue.buildGeo(engine, { ...model, controlsPerCapita });
    return glue.quick(engine);
  };
  assert.deepEqual(quickWith(undefined), quickWith([false, false]));
  assert.notDeepEqual(quickWith([true]), quickWith([false]));
  const kpi = model.kpi.flat();
  writeInput(engine, kpi);
  engine.mmm_set_geo_kpi(model.kpi.length);
  writeInput(engine, kpi);
  assert.equal(engine.mmm_push_geo_control(0, 3), ERROR_INPUT);
});
