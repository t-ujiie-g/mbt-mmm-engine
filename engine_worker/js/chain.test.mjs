// The quick estimate and a chain of the wasm-gc entry against the engine called directly, bit for bit.
//   node --test engine_worker/js/chain.test.mjs
import assert from "node:assert/strict";
import { test } from "node:test";
import { WEEKS_PER_YEAR, camelKeys, loadDataset, readGolden } from "../../bench/lib/harness.mjs";
import { ERRORS } from "./codes.mjs";
import * as glue from "./engine.mjs";
import { call, readOutput } from "./host.mjs";
import { benchEngine, build, buildDescribed, describedOf, engine } from "./testing.mjs";

const { input: ERROR_INPUT } = ERRORS;

// The same model in the bench entry, from a description of its channels so that its sampler keeps
// every coordinate it draws.
const buildInBench = () => loadDataset(benchEngine, describedOf("weekly_3ch").d, WEEKS_PER_YEAR);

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
  const byVariable = Object.fromEntries(described.weekly_mixed.channels.map((c) => [c.variable, camelKeys(c.priors)]));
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
  // Priors whose alphaA and alphaB, and ecMu and ecSd, differ reach the model each in its place.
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
