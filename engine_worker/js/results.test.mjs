// What the wasm-gc entry says of the pooled draws, against the goldens: the summary with its labels,
// the layers, the reallocation, the fit, the spans and the response curves.
//   node --test engine_worker/js/results.test.mjs
import assert from "node:assert/strict";
import { test } from "node:test";
import { WEEKS_PER_YEAR, camelKeys, fixtureConfig, readGolden } from "../../bench/lib/harness.mjs";
import { ERRORS, FLAGS, INPUT_FLAGS, LEVELS, flagWord } from "./codes.mjs";
import * as glue from "./engine.mjs";
import { writeInput } from "./host.mjs";
import { C, T, buildDescribed, call, closeSummary, dataset, describedOf, engine, inOrder, pool, poolEffects, snake, within } from "./testing.mjs";

const { input: ERROR_INPUT } = ERRORS;

// MODEL.md "Reliability labels": LOW_FLAGS of the reference.
const LOW_FLAGS = ["prior_dominated", "wide_interval", "not_converged", "reported_outcome", "reported_kpi", "many_divergent_transitions", "negative_baseline", "seasonal_overlap", "season_unchecked", "small_effect", "kpi_like_control", "kpi_like_mediator", "negative_own", "daily_carryover"];
const labelOf = (level, flags) => (level === "low" || flags.some((f) => LOW_FLAGS.includes(f)) ? "low" : flags.length > 0 ? "medium" : "high");

test("the summary of the draws of results.json is results.json within 1e-10", () => {
  const golden = readGolden("results.json").weekly_3ch;
  pool(golden.draws);
  const n = golden.draws[0].length;
  const got = glue.summarise(engine, [], golden.multipliers, T, C);
  const check = (s, want, at) => {
    for (const q of ["mean", "q05", "q50", "q95"]) assert.ok(within(s[q], at(want[q]), 1e-10), q);
  };
  got.baseline.forEach((s, t) => check(s, golden.baseline, (v) => v[t]));
  check(got.baselineShare, golden.baseline_share, (v) => v);
  // Positive here: the run takes no negative_baseline.
  assert.ok(got.baselineShare.q50 > 0);
  assert.ok(!got.run.flags.includes("negative_baseline"));
  got.contributions.forEach((series, i) => series.forEach((s, t) => check(s, golden.contributions, (v) => v[t][i])));
  got.channels.forEach((channel, i) => {
    for (const key of ["contribution", "roi", "share", "marginalRoi"]) check(channel[key], golden[snake(key)], (v) => v[i]);
    channel.responseCurve.forEach((s, m) => check(s, golden.response_curves, (v) => v[i][m]));
  });
  assert.equal(got.run.draws, golden.draws.length);
  assert.equal(got.run.mediaHistory, 0);
  assert.equal(engine.mmm_quick(), n);
});

test("the flags of the engine are MODEL.md's, in the order of their bits", () => {
  assert.deepEqual(FLAGS, [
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
    "kpi_like_mediator",
    "negative_own",
    "daily_carryover",
  ]);
  assert.deepEqual(INPUT_FLAGS, ["reported_outcome", "no_search_volume", "demand_harvesting", "reported_kpi"]);
  assert.equal(flagWord(["no_search_volume", "reported_kpi"]), (1 << 4) | (1 << 15));
  assert.throws(() => flagWord(["small_effect"]), RangeError);
});

test("a channel's flags from the inputs reach its label, and each one's level is MODEL.md's", () => {
  const [name, golden] = Object.entries(readGolden("reliability.json")).find(([, g]) => g.runs !== undefined);
  const base = describedOf(name);
  const C = golden.channels.length;
  const run = golden.runs[0];
  for (const extra of [["no_search_volume"], ["demand_harvesting"], ["reported_outcome"], ["reported_kpi"], ["demand_harvesting", "reported_kpi"]]) {
    const model = { ...base, d: { ...base.d, channels: base.d.channels.map((c, i) => ({ ...c, flags: i === 0 ? extra : [] })) } };
    const n = buildDescribed(model);
    poolEffects(golden.effect_draws, n, run.divergent);
    const got = glue.summarise(engine, [], [1], model.d.kpi.length, C);
    got.channels.forEach(({ reliability: r }, i) => {
      const flags = [...(i === 0 ? extra : []), ...golden.data.channels[i].flags, ...golden.posterior[i].flags, ...golden.effect[i], ...run.flags];
      assert.deepEqual(r.flags, inOrder(flags), `${extra} ${i}`);
      assert.equal(r.label, labelOf(golden.data.data_level, flags), `${extra} ${i}`);
    });
  }
  // A control that is the KPI again: every channel takes the flag of the run and is low, and the
  // summary names the control.
  {
    const kpi = base.d.kpi;
    const model = { ...base, d: { ...base.d, controls: [...base.d.controls, kpi.map((v, t) => 2 * v + (t % 3))] } };
    const n = buildDescribed(model);
    poolEffects(golden.effect_draws, n, run.divergent);
    const got = glue.summarise(engine, [], [1], kpi.length, C);
    assert.deepEqual(got.run.flags, inOrder([...run.flags, "kpi_like_control"]));
    assert.deepEqual(got.run.kpiLikeControls, [base.d.controls.length]);
    got.channels.forEach(({ reliability: r }) => assert.equal(r.label, "low"));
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
    poolEffects(golden.effect_draws, n, run.divergent);
    const got = glue.summarise(engine, [], [1], model.d.kpi.length, C);
    assert.equal(got.run.draws, run.draws);
    assert.equal(got.run.divergent, run.divergent);
    assert.deepEqual(got.run.flags, inOrder(run.flags));
    assert.equal(got.run.dataLevel, golden.data.data_level);
    assert.equal(got.run.pointsPerEffect, golden.data.points_per_effect);
    got.channels.forEach(({ reliability: r }, i) => {
      const data = golden.data.channels[i];
      const posterior = golden.posterior[i];
      assert.equal(r.label, run.labels[i]);
      assert.deepEqual(r.flags, inOrder([...data.flags, ...posterior.flags, ...golden.effect[i], ...run.flags]));
      for (const key of ["contraction", "intervalRatio", "rhat", "essBulk"]) {
        assert.ok(within(r[key], posterior[snake(key)], 1e-9), key);
      }
      assert.equal(r.activePeriods, data.active_periods);
      assert.equal(r.maxCorrelationWith, data.max_correlation_with);
      for (const key of ["variation", "maxCorrelation"]) assert.ok(within(r[key], data[snake(key)], 1e-9), key);
    });
  }
}

test("the layers of the draws of layers.json are layers.json within 1e-10, and all advertising takes the lowest label of the channels with spend", () => {
  const golden = readGolden("layers.json");
  const pooled = golden.pooled_roi.weekly_3ch;
  const caseOf = (members) => pooled.cases.find((c) => JSON.stringify(c.members) === JSON.stringify(members));
  pool(pooled.draws);
  const summary = glue.summarise(engine, [], [1], T, C);
  const got = glue.layers(engine, [0, 1, 1], C);
  const check = (s, want) => ["mean", "q05", "q50", "q95"].forEach((q) => assert.ok(within(s[q], want[q], 1e-10), q));
  check(got.groups[0], caseOf([0]));
  check(got.groups[1], caseOf([1, 2]));
  check(got.all.roi, caseOf([0, 1, 2]));
  const lowest = Math.max(...summary.channels.map((c) => LEVELS.indexOf(c.reliability.label)));
  assert.equal(got.all.label, LEVELS[lowest]);
  // No group: only all advertising, and no channel has a partner.
  const none = glue.layers(engine, [-1, -1, -1], C);
  assert.equal(none.groups.length, 0);
  check(none.all.roi, caseOf([0, 1, 2]));
  assert.ok(none.channels.every((c) => c.partner === -1 && Number.isNaN(c.correlation) && !c.tradesOff));
});

test("the trade-offs of the effect draws of reliability.json are layers.json's: partners and flags identical, correlations within 1e-12", () => {
  const kept = readGolden("reliability.json");
  for (const t of readGolden("layers.json").trade_offs.filter((t) => t.name in kept)) {
    const golden = kept[t.name];
    const C = golden.channels.length;
    const n = buildDescribed(describedOf(t.name));
    poolEffects(golden.effect_draws, n);
    call(engine, "mmm_summarise", [1]);
    const got = glue.layers(engine, t.group_of, C);
    t.trade_offs.forEach((want, i) => {
      assert.equal(got.channels[i].partner, want.partner);
      assert.equal(got.channels[i].tradesOff, want.trades_off);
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

test("the trade-offs of the effect draws made to trade off reach the glue", () => {
  const golden = readGolden("layers.json");
  for (const t of golden.trade_offs.filter((t) => t.name === "made_to_trade_off")) {
    const C = t.group_of.length;
    const n = buildDescribed(describedOf("weekly_mixed"));
    poolEffects(t.effect, n);
    call(engine, "mmm_summarise", [1]);
    const got = glue.layers(engine, t.group_of, C);
    t.trade_offs.forEach((want, i) => {
      assert.equal(got.channels[i].partner, want.partner);
      assert.equal(got.channels[i].tradesOff, want.trades_off);
    });
  }
  assert.ok(golden.trade_offs.some((t) => t.name === "made_to_trade_off" && t.trade_offs.some((x) => x.trades_off)));
});

test("reallocation over the draws of reallocation.json is reallocation.json: steps identical, values within 1e-10", () => {
  const golden = readGolden("reallocation.json").weekly_3ch;
  pool(golden.draws);
  assert.deepEqual(glue.defaultReallocation(engine), { range: 0.3, steps: 1000 });
  for (const want of golden.cases) {
    const found = glue.reallocate(engine, C, { budget: want.budget_asked ?? null, lower: want.lower ?? null, upper: want.upper ?? null });
    assert.ok(within(found.budget, want.budget, 1e-12));
    found.channels.forEach((c, i) => {
      assert.ok(within(c.spendBefore, want.spend_before[i], 1e-12));
      assert.ok(within(c.spendAfter, want.spend_after[i], 1e-12));
      assert.equal(c.steps, want.steps_taken[i]);
      for (const key of ["contributionBefore", "contributionAfter", "roiAfter"]) {
        assert.ok(closeSummary(c[key], want[snake(key)], (v) => v[i], 1e-10), key);
      }
    });
    assert.ok(closeSummary(found.totalBefore, want.total_before, (v) => v, 1e-10));
    assert.ok(closeSummary(found.totalAfter, want.total_after, (v) => v, 1e-10));
    // The uplift is a difference of two close totals: its tolerance is relative to them.
    assert.ok(Math.abs(found.uplift.mean - want.uplift.mean) <= 1e-10 * Math.abs(want.total_before.mean));
  }
  assert.throws(() => glue.reallocate(engine, C, { steps: 0 }), { name: "EngineError", code: "plan" });
  assert.throws(() => glue.reallocate(engine, C, { budget: -1 }), { name: "EngineError", code: "plan" });
  assert.throws(() => glue.reallocate(engine, C, { lower: [1, 1, 1], upper: [0.5, 0.5, 0.5] }), { code: "plan" });
  for (const refused of [{ lower: [1, 1, 1] }, { lower: [1, 1], upper: [1, 1, 1, 1] }, { lower: [], upper: [] }, { budget: NaN }, { budget: "5" }, { steps: 100.9 }, { steps: 2 ** 32 + 100 }]) {
    assert.throws(() => glue.reallocate(engine, C, refused), RangeError, JSON.stringify(refused));
  }
  assert.throws(() => glue.reallocate(engine, C, { steps: 100_001 }), { code: "plan" });
  writeInput(engine, [1, 1]);
  assert.equal(engine.mmm_reallocate(NaN, 1000, -1), ERROR_INPUT);
});

test("reallocation over sets of periods is reallocation_periods.json, and a set it cannot use is refused", () => {
  const { steps, datasets } = readGolden("reallocation_periods.json");
  const { draws, cases } = datasets.weekly_3ch;
  pool(draws[0]);
  for (const want of cases) {
    const { periods, budget_asked: budget, lower, upper } = want;
    const found = glue.reallocate(engine, C, { budget, lower, upper, steps, periods });
    assert.deepEqual(found.periods, periods);
    assert.ok(within(found.budget, want.budget, 1e-12));
    found.channels.forEach((c, i) => {
      assert.equal(c.steps, want.steps_taken[i]);
      assert.ok(within(c.spendBefore, want.spend_before[i], 1e-12) && within(c.spendAfter, want.spend_after[i], 1e-12));
      if (want.boundary[i] === null) assert.ok(Number.isNaN(c.boundary));
      else assert.ok(within(c.boundary, want.boundary[i], 1e-12));
      for (const key of ["contributionBefore", "contributionAfter", "roiAfter"]) assert.ok(closeSummary(c[key], want[snake(key)], (v) => v[i], 1e-10), key);
    });
    assert.ok(closeSummary(found.totalAfter, want.total_after, (v) => v, 1e-10));
  }
  const whole = glue.reallocate(engine, C, { steps });
  assert.equal(whole.periods, null);
  assert.ok(whole.channels.every((c) => c.boundary === 1));
  for (const periods of [[], [T], [4, 4]]) assert.throws(() => glue.reallocate(engine, C, { periods }), { code: "plan" });
  writeInput(engine, [0.5]);
  for (const count of [1, 2, -2]) assert.equal(engine.mmm_reallocate(NaN, 10, count), ERROR_INPUT);
});

test("the fit and the holdout of fit.json, in the sample and on the periods held out, within 1e-10", () => {
  const golden = readGolden("fit.json").weekly_3ch;
  const metrics = (found, want) => {
    for (const key of ["r2", "mape", "mapeExcluded", "wmape"]) assert.ok(within(found[key], want[snake(key)], 1e-10), key);
  };
  pool(golden.draws);
  const found = glue.fit(engine, T);
  assert.equal(found.fitted.length, T);
  golden.fitted.forEach((v, t) => assert.ok(within(found.fitted[t], v, 1e-10)));
  metrics(found.metrics, golden.in_sample);
  // The holdout: refit on the earlier periods, given what happened in the rest.
  const H = glue.holdoutLength(engine, new Array(T).fill(true));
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
  assert.throws(() => glue.holdoutLength(engine, []), { code: "input" });
  writeInput(engine, [1, 2, 3]);
  assert.equal(engine.mmm_fit_metrics(), ERROR_INPUT);
});

test("the results over spans match spans.json, and spans outside the data are refused", () => {
  const golden = readGolden("spans.json").weekly_3ch;
  pool(golden.draws);
  const found = glue.spans(engine, C, golden.spans);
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
  assert.throws(() => glue.spans(engine, C, [{ first: T - 2, periods: 3 }]), /plan/);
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

test("the totals over sets of periods match period_totals.json, and bad sets are refused", () => {
  const { sets, multipliers, datasets } = readGolden("period_totals.json");
  const { draws, totals } = datasets.weekly_3ch;
  pool(draws[0]);
  const found = glue.periodTotals(engine, sets, multipliers);
  found.forEach((got, j) => {
    const want = totals[j];
    assert.deepEqual(got.channels, want.channels);
    assert.ok(within(got.spend, want.spend, 1e-12) && within(got.boundary, want.boundary, 1e-12));
    for (const key of ["total", "roas", "marginal"]) got[key].forEach((s, k) => assert.ok(closeSummary(s, want[key], (v) => v[k], 1e-10), `${key} ${j} ${k}`));
  });
  // Without a multiplier what the sets are is left.
  assert.deepEqual(glue.periodTotals(engine, sets, []), found.map((f) => ({ ...f, total: [], roas: [], marginal: [] })));
  for (const [bad, ms] of [[[[0], []], [1]], [[[0], [T]], [1]], [[[0]], [-1]]]) assert.throws(() => glue.periodTotals(engine, bad, ms), { code: "plan" });
  assert.throws(() => glue.periodTotals(engine, [], [1]), { code: "input" });
  for (const [input, count] of [[[1, 0.5], 1], [[3, 0, 1], 1], [[-1, 0], 1], [[0.5, 0], 1], [[1, 0, 1], 3], [[1, 0], -1]]) {
    writeInput(engine, input);
    assert.equal(engine.mmm_period_totals(count), ERROR_INPUT);
  }
});

test("a model of days makes every channel low, with weekday columns or without, and one of weeks does not", () => {
  const { dataset: d } = readGolden("daily.json");
  const config = camelKeys(d.config);
  const flagsWith = (changed) => {
    glue.build(engine, { kpi: d.kpi, controls: [], channels: [{ variable: "media", effect: "roi", spend: d.spend, media: d.spend, frequency: null }], periodsPerYear: 365.25, config: { ...config, ...changed } });
    const draws = Float64Array.from(glue.quick(engine));
    const { run, channels } = glue.summarise(engine, [{ draws, divergent: 0 }], [1], d.kpi.length, 1);
    return { run, channels };
  };
  assert.ok(config.firstWeekday >= 0);
  for (const firstWeekday of [config.firstWeekday, -1]) {
    const days = flagsWith({ firstWeekday });
    assert.ok(days.run.flags.includes("daily_carryover"));
    days.channels.forEach((c) => assert.ok(c.reliability.label === "low" && c.reliability.flags.includes("daily_carryover")));
  }
  const weeks = flagsWith({ firstWeekday: -1, period: WEEKS_PER_YEAR });
  assert.ok([weeks.run, ...weeks.channels.map((c) => c.reliability)].every((x) => !x.flags.includes("daily_carryover")));
});

test("the models of a full funnel, linear channels included, are read as in funnel.json", () => {
  let linear = 0;
  for (const models of Object.values(readGolden("funnel.json"))) {
    for (const { inputs, n_params, points, contributions, response_curves, multipliers } of models) {
      const geo = inputs.geos.length > 1;
      const channels = inputs.specs.map(({ variable = "media", effect = "roi", ...priors }, i) => ({
        variable,
        effect,
        priors: { ...glue.defaultPriors(engine, variable), ...priors },
        spend: inputs.spend[i],
        media: inputs.media[i],
        frequency: inputs.frequency[i],
      }));
      linear += channels.filter((c) => c.variable === "linear").length;
      const weeks = inputs.kpi[0].length;
      const model = {
        kpi: geo ? inputs.kpi : inputs.kpi[0],
        population: inputs.population,
        controls: inputs.controls,
        channels,
        config: fixtureConfig(weeks, WEEKS_PER_YEAR),
        kpiValue: inputs.kpi_value,
      };
      assert.equal(glue.build(engine, model), n_params, inputs.name);
      const got = glue.summarise(engine, [{ draws: points[0].theta, divergent: 0 }], multipliers, weeks, channels.length);
      contributions.forEach((series, i) => {
        series.forEach((v, t) => assert.ok(within(got.contributions[i][t].mean, v, 1e-10), `${inputs.name} ${i} ${t}`));
        response_curves[i].forEach((v, m) => assert.ok(within(got.channels[i].responseCurve[m].mean, v, 1e-10), `${inputs.name} ${i} curve ${m}`));
      });
    }
  }
  assert.equal(linear, 4);
});
