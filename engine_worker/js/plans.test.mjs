// The plans of future periods through the wasm-gc entry: the forecast, the next move and the
// evaluation of an event, against the goldens.
//   node --test engine_worker/js/plans.test.mjs
import assert from "node:assert/strict";
import { test } from "node:test";
import { camelKeys, readGolden } from "../../bench/lib/harness.mjs";
import { ERRORS } from "./codes.mjs";
import * as glue from "./engine.mjs";
import { call, readOutput, writeInput } from "./host.mjs";
import { C, T, buildDescribed, closeSummary, dataset, describedOf, engine, pool, within } from "./testing.mjs";

const { input: ERROR_INPUT } = ERRORS;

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
    assert.ok(within(found.effectiveDraws, want.effective_draws, 1e-9));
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
  assert.ok(long.effectiveDraws < 0.4 * long.draws);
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
    found.channelTotals.forEach((s, i) => assert.ok(closeSummary(s, want.channel_totals, (v) => v[i], tolerance)));
    assert.ok(closeSummary(found.uplift, want.uplift, (v) => v, tolerance));
    assert.ok(closeSummary(found.expectedTotal, want.expected_total, (v) => v, tolerance));
    if (want.noise_seed === undefined) {
      assert.equal(found.predicted, null);
      assert.equal(found.predictedTotal, null);
    } else {
      found.predicted.forEach((s, h) => assert.ok(closeSummary(s, want.predicted, (v) => v[h], tolerance)));
      assert.ok(closeSummary(found.predictedTotal, want.predicted_total, (v) => v, tolerance));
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

test("a model of days without channels runs, summarises and forecasts with its weekday columns", () => {
  const golden = readGolden("daily.json");
  const d = golden.dataset;
  const model = { kpi: d.kpi, controls: [], channels: [], periodsPerYear: 365.25, config: camelKeys(d.config) };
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
  assert.equal(found.channelTotals.length, 0);
  assert.ok(found.predictedTotal.q05 < found.predictedTotal.q95);
  // Saturday and Sunday: the weekday shape continues into the forecast.
  const days = found.expected.map((s) => s.q50);
  assert.equal(days.length, 7);
  assert.ok(days.every(Number.isFinite));
});

test("the evaluation of an event, its check windows and its label match event.json", () => {
  const golden = readGolden("event.json");
  const d = readGolden("daily.json").dataset;
  const model = { kpi: d.kpi, controls: [], channels: [{ variable: "media", effect: "roi", spend: d.spend, media: d.spend, frequency: null }], periodsPerYear: 365.25, config: camelKeys(d.config) };
  glue.build(engine, model);
  writeInput(engine, golden.draws.flat());
  assert.equal(engine.mmm_pool_chain(0), 1);
  const found = glue.eventEffect(engine, 0, 1, { horizon: golden.actual.length, controls: [], media: [golden.media], actual: golden.actual, segments: golden.segments.map(([first, days]) => ({ first, days })), seed: golden.noise_seed });
  const close = (a, b) => assert.ok(Math.abs(a - b) <= 1e-10 * Math.max(1, Math.abs(b)), `${a} vs ${b}`);
  found.forEach((got, j) => {
    const want = golden.segments_found[j];
    assert.deepEqual([got.first, got.periods], [want.first, want.periods]);
    close(got.actual, want.actual);
    for (const key of ["baseline", "multiplier", "uplift"]) for (const stat of ["mean", "q05", "q50", "q95"]) close(got[key][stat], want[key][stat]);
  });
  // A segment outside the plan, and an actual KPI with a number that is not finite.
  assert.throws(() => glue.eventEffect(engine, 0, 1, { horizon: golden.actual.length, controls: [], media: [golden.media], actual: golden.actual, segments: [{ first: 20, days: 5 }], seed: 1 }), /plan/);
  assert.throws(() => glue.eventEffect(engine, 0, 1, { horizon: golden.actual.length, controls: [], media: [golden.media], actual: golden.actual.map((v, i) => (i === 2 ? NaN : v)), segments: [{ first: 0, days: 2 }], seed: 1 }), /plan/);
  assert.throws(() => glue.eventEffect(engine, 0, 1, { horizon: golden.actual.length, controls: [], media: [golden.media], actual: golden.actual.slice(1), segments: [{ first: 0, days: 2 }], seed: 1 }), RangeError);
  for (const c of golden.check_windows) {
    if (c.length < 1) continue;
    assert.deepEqual(glue.checkWindows(engine, c.start, c.length, c.declared.map(([first, days]) => ({ first, days })), 365.25), c.starts);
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
    assert.deepEqual(glue.eventLabel(engine, c.n_times, 365.25, c.checks.map(([q05, q95]) => ({ q05, q95 })), c.kpi_like), { label: c.label, flags: c.flags, off: c.off });
  }
  writeInput(engine, [1]);
  assert.equal(engine.mmm_event_label(730, 365.25, 0), ERROR_INPUT);
  assert.equal(engine.mmm_check_windows(730, 14, 365.25), ERROR_INPUT);
  // The smallest inputs that are accepted, and the first that are not.
  const day = { horizon: 1, controls: [], media: [[golden.media[0]]], actual: [golden.actual[0]], seed: 1 };
  const [one] = glue.eventEffect(engine, 0, 1, { ...day, segments: [{ first: 0, days: 1 }] });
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
  assert.deepEqual(glue.eventLabel(engine, 5, 1, [{ q05: 0.95, q95: 1.05 }]), { label: "high", flags: [], off: 0 });
  writeInput(engine, []);
  assert.equal(engine.mmm_event_label(-1, 365.25, 0), ERROR_INPUT);
  assert.equal(engine.mmm_event_label(5, 0.5, 0), ERROR_INPUT);
  assert.equal(engine.mmm_event_label(5, 1, 2), ERROR_INPUT);
  assert.deepEqual(glue.eventLabel(engine, 5, 1, [{ q05: 0.95, q95: 1.05 }], true), { label: "low", flags: ["kpi_like_control"], off: 0 });
  // A declared period is a pair of whole numbers that an Int32 holds.
  assert.deepEqual(glue.checkWindows(engine, 800, 14, [{ first: 2147483647, days: 1 }, { first: -2147483648, days: 1 }], 365.25), [786, 772, 758, 744]);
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
  const [whole] = glue.eventEffect(engine, K, C, { ...plan, actual, segments: [{ first: 0, days: H }], seed });
  assert.deepEqual(whole.baseline, glue.forecast(engine, K, C, { ...plan, noiseSeed: seed }).predictedTotal);
  assert.notDeepEqual(whole.baseline, glue.forecast(engine, K, C, { ...plan, noiseSeed: 7 }).predictedTotal);
});
