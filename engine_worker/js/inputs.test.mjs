// The dataset, its defaults and checks before a run, and what the wasm-gc entry refuses.
//   node --test engine_worker/js/inputs.test.mjs
import assert from "node:assert/strict";
import { test } from "node:test";
import { WEEKS_PER_YEAR, camelKeys, readGolden } from "../../bench/lib/harness.mjs";
import { LIMITS } from "../../npm/src/limits.ts";
import { ERRORS, PRIOR_KEYS } from "./codes.mjs";
import * as glue from "./engine.mjs";
import { MAX_INPUT_BYTES, writeInput } from "./host.mjs";
import { C, FIXTURE, T, build, call, dataset, describedOf, engine, pool, within, zeros } from "./testing.mjs";

const { input: ERROR_INPUT, data: ERROR_DATA, channel: ERROR_CHANNEL, scale: ERROR_SCALE, knots: ERROR_KNOTS } = ERRORS;

test("the default config and priors are those of MODEL.md", () => {
  // Three years of weeks: a knot a year plus one, order 8, the seasonal prior 1 / k, rho 0.5.
  assert.deepEqual([...call(engine, "mmm_default_config", [], T, WEEKS_PER_YEAR)], [4, 8, WEEKS_PER_YEAR, 8, 1, 1, 0.5, -1]);
  assert.equal(call(engine, "mmm_default_config", [], 36, 12)[1], 6);
  assert.equal(call(engine, "mmm_default_config", [], 51, WEEKS_PER_YEAR)[1], 0);
  // A config without the seasonal prior and the correlation of groups (NaN) takes their defaults.
  const c = FIXTURE;
  const quickWith = (sd, power, rho) => {
    build();
    assert.ok(engine.mmm_build(c.nKnots, c.fourierOrder, c.period, c.maxLag, sd, power, rho, -1, 1) > 0);
    return call(engine, "mmm_quick", []);
  };
  const absent = quickWith(NaN, NaN, NaN);
  assert.deepEqual(absent, quickWith(1, 1, 0.5));
  assert.notDeepEqual(absent, quickWith(5, 0, 0));
  assert.equal(call(engine, "mmm_default_priors", [], 0).length, PRIOR_KEYS.length);
  assert.equal(call(engine, "mmm_default_priors", [], 1).length, PRIOR_KEYS.length);
  assert.equal(call(engine, "mmm_default_priors", [], 2).length, PRIOR_KEYS.length);
  assert.equal(engine.mmm_default_priors(3), ERROR_INPUT);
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

test("what the channels share of the KPI's season is reliability.json's within 1e-9, and so is the flag", () => {
  const same = (got, want, what) => assert.ok(want === null ? Number.isNaN(got) : within(got, want, 1e-9), what);
  for (const [name, golden] of Object.entries(readGolden("reliability.json"))) {
    const { d } = describedOf(name);
    const found = glue.seasonOverlaps(engine, d.kpi, d.media, golden.periods_per_year);
    assert.equal(found.length, golden.data.channels.length);
    golden.data.channels.forEach((c, i) => {
      same(found[i].calendarShare, c.calendar_share, `${name} ${i}`);
      same(found[i].correlation, c.season_correlation, `${name} ${i}`);
      assert.equal(found[i].overlaps, c.flags.includes("seasonal_overlap"), `${name} ${i}`);
    });
  }
  assert.deepEqual(glue.seasonOverlaps(engine, [1, 2, 3], [], 52), []);
  writeInput(engine, [1, 2, 3, 4]);
  for (const [n, year] of [[3, 52], [1, 52], [5, 52], [2, 0.5]]) assert.equal(engine.mmm_season_overlaps(n, year), ERROR_INPUT);
});

test("the limits are the engine's constants, and npm's copy of them is the same", () => {
  assert.equal(engine.mmm_limits(), 29);
  assert.deepEqual(glue.limits(engine), { ...LIMITS });
});

test("the prior steps and conversions are those of MODEL.md \"Priors as they are asked\"", () => {
  assert.deepEqual(glue.priorSteps(engine), {
    carryover: { unknown: { alphaA: 1, alphaB: 1 }, quick: { alphaA: 1, alphaB: 3 }, lasting: { alphaA: 3, alphaB: 2 } },
    saturation: { default: { ecMu: 0.8, ecSd: 0.8 }, early: { ecMu: 0.4, ecSd: 0.4 }, late: { ecMu: 2, ecSd: 1 } },
  });
  const range = glue.roiPriorFromRange(engine, 0.5, 3);
  assert.ok(within(range.roiMu, 0.20273255405408225, 1e-14));
  assert.ok(within(range.roiSd, 0.5446562052299007, 1e-14));
  const reading = glue.roiPriorReading(engine, range, 0.5);
  assert.ok(within(reading.low, 0.5, 1e-14) && within(reading.high, 3, 1e-14) && within(reading.above, 0.95, 1e-12));
  const fallback = glue.roiPriorReading(engine, { roiMu: 0.2, roiSd: 0.9 });
  assert.ok(within(fallback.above, 0.5879, 1e-4));
  const experiment = glue.roiPriorFromEstimate(engine, 1.8, 0.6);
  assert.ok(within(Math.exp(experiment.roiMu + experiment.roiSd ** 2 / 2), 1.8, 1e-14));
  for (const [low, high] of [[0, 1], [2, 2], [3, 1], [NaN, 1]]) assert.equal(glue.roiPriorFromRange(engine, low, high), null);
  for (const [estimate, se] of [[0, 1], [1, 0], [1, -1], [Infinity, 1]]) assert.equal(glue.roiPriorFromEstimate(engine, estimate, se), null);
  for (const [prior, value] of [[{ roiMu: 0, roiSd: 0 }, 1], [{ roiMu: NaN, roiSd: 1 }, 1], [{ roiMu: 0, roiSd: 1 }, 0]]) {
    assert.equal(glue.roiPriorReading(engine, prior, value), null);
  }
  const count = readGolden("channels.json").weekly_count;
  const paid = glue.paidTotalPrior(engine, count.kpi_total, count.spend_total);
  assert.ok(within(paid.roiMu, count.channels[0].priors.roi_mu, 1e-12));
  assert.ok(within(paid.roiSd, count.channels[0].priors.roi_sd, 1e-12));
  assert.equal(glue.paidTotalPrior(engine, count.kpi_total, []), null);
  assert.equal(glue.paidTotalPrior(engine, 0, count.spend_total), null);
  assert.equal(glue.paidTotalPrior(engine, count.kpi_total, [1, 0]), null);
});

test("a control or a channel pushed after the model is built drops the model and its runs", () => {
  for (const push of ["control", "channel"]) {
    const n = build();
    assert.ok(n > 0);
    assert.equal(call(engine, "mmm_quick", []).length, n);
    const series = push === "control" ? dataset.controls[0] : [...PRIOR_KEYS.map(() => 1), ...dataset.spend[0], ...dataset.spend[0], ...new Array(T).fill(0)];
    writeInput(engine, series);
    assert.ok((push === "control" ? engine.mmm_push_control(1, 0) : engine.mmm_push_channel(0, 0, 0, 1, 0)) > 0);
    assert.equal(engine.mmm_quick(), ERROR_INPUT);
    assert.equal(engine.mmm_fit(), ERROR_INPUT);
  }
});

test("inputs it cannot use are refused with an error code, and nothing is computed without a model", () => {
  engine.mmm_reset();
  assert.equal(engine.mmm_quick(), ERROR_INPUT);
  assert.equal(engine.mmm_chain_advance(1), ERROR_INPUT);
  assert.equal(engine.mmm_chain_divergent(), ERROR_INPUT);
  assert.ok(Number.isNaN(engine.mmm_chain_step()));
  writeInput(engine, [1]);
  assert.equal(engine.mmm_summarise(), ERROR_INPUT);
  assert.equal(engine.mmm_reallocate(NaN, 1000, -1), ERROR_INPUT);
  assert.equal(engine.mmm_forecast(1, 0, 0, 0), ERROR_INPUT);
  assert.equal(engine.mmm_fit(), ERROR_INPUT);
  assert.equal(engine.mmm_pool_chain(0), ERROR_INPUT);
  assert.equal(engine.mmm_push_control(1, 0), ERROR_INPUT);
  assert.equal(engine.mmm_build(4, 2, 52, 8, 5, 0, 0, -1, 1), ERROR_INPUT);
  assert.equal(engine.mmm_input(-1), -1);
  assert.equal(engine.mmm_input(2 ** 30), -1);
  // A control or a channel of the wrong length.
  writeInput(engine, dataset.kpi);
  engine.mmm_set_kpi(1);
  writeInput(engine, dataset.kpi.slice(1));
  assert.equal(engine.mmm_push_control(1, 0), ERROR_INPUT);
  const priors = call(engine, "mmm_default_priors", [], 0);
  writeInput(engine, [...priors, ...dataset.spend[0], ...dataset.spend[0]]);
  assert.equal(engine.mmm_push_channel(0, 0, 0, 1, 0), ERROR_INPUT);
  writeInput(engine, [...priors, ...dataset.spend[0], ...dataset.spend[0], ...zeros]);
  assert.equal(engine.mmm_push_channel(3, 0, 0, 1, 0), ERROR_INPUT);
  // A flag word with a bit that is not a flag from the inputs.
  assert.equal(engine.mmm_push_channel(0, 0, 1 << 0, 1, 0), ERROR_INPUT);
  assert.equal(engine.mmm_push_channel(0, 0, 1 << 16, 1, 0), ERROR_INPUT);
  assert.equal(engine.mmm_push_channel(0, 0, -1, 1, 0), ERROR_INPUT);
  assert.equal(engine.mmm_push_channel(0, 0, 0, 1, 0), 1);
  // More knots than periods, then a channel that never spends.
  assert.equal(engine.mmm_build(T + 1, 2, 52, 8, 5, 0, 0, -1, 1), ERROR_KNOTS);
  // More seasonal columns than periods, refused before anything is allocated.
  assert.equal(engine.mmm_build(1, Math.floor(T / 2) + 1, 52, 8, 5, 0, 0, -1, 1), ERROR_KNOTS);
  assert.equal(engine.mmm_build(1, 1e9, 52, 8, 5, 0, 0, -1, 1), ERROR_KNOTS);
  writeInput(engine, dataset.kpi);
  engine.mmm_set_kpi(1);
  writeInput(engine, [...priors, ...zeros, ...zeros, ...zeros]);
  engine.mmm_push_channel(0, 0, 0, 1, 0);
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
  assert.equal(engine.mmm_reallocate(NaN, 1000, -1), ERROR_INPUT);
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
    engine.mmm_set_kpi(1);
    writeInput(engine, [...channelPriors, ...spend, ...spend, ...zeros]);
    assert.equal(engine.mmm_push_channel(0, 0, 0, 1, 0), 1);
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
  engine.mmm_set_kpi(1);
  assert.equal(engine.mmm_build(4, 2, 52, 8, 5, 0, 0, -1, 1), 9);
});

test("a year, a baseline or a plan too long to compute is refused, not trapped on", () => {
  const years = [Infinity, NaN, 2e9, 2 ** 30];
  for (const year of years) {
    writeInput(engine, dataset.kpi);
    assert.equal(engine.mmm_recurring_peaks(year), ERROR_INPUT);
    assert.equal(engine.mmm_calendar_share(year), ERROR_INPUT);
    assert.equal(engine.mmm_season_overlaps(T, year), ERROR_INPUT);
    assert.equal(engine.mmm_default_config(T, year), ERROR_INPUT);
    writeInput(engine, []);
    assert.equal(engine.mmm_check_windows(800, 14, year), ERROR_INPUT);
    assert.equal(engine.mmm_event_label(730, year, 0), ERROR_INPUT);
    build();
    assert.equal(engine.mmm_build(4, 2, year, 8, 5, 0, 0, -1, 1), ERROR_INPUT);
  }
  // Under one period a year no season could be checked.
  for (const year of [0, 0.5]) {
    build();
    assert.equal(engine.mmm_build(4, 2, year, 8, 5, 0, 0, -1, 1), ERROR_INPUT);
  }
  // The longest year accepted has no season to read in the data.
  const n = build();
  assert.equal(engine.mmm_build(FIXTURE.nKnots, FIXTURE.fourierOrder, 2 ** 30 - 1, 8, 5, 0, 0, -1, 1), n);
  writeInput(engine, new Array(n).fill(0));
  engine.mmm_pool_chain(0);
  writeInput(engine, [1]);
  assert.ok(engine.mmm_summarise() > 0);

  // 50,000 periods with a knot each: n_times * n_knots is past an Int32.
  writeInput(engine, Array.from({ length: 50_000 }, (_, t) => t % 7));
  engine.mmm_set_kpi(1);
  assert.equal(engine.mmm_build(50_000, 0, 52, 0, 5, 0, 0, -1, 1), ERROR_KNOTS);
  assert.equal(engine.mmm_build(1, 25_000, 52, 0, 5, 0, 0, -1, 1), ERROR_KNOTS);

  // A plan of a model without controls and channels has no values that would bound its horizon.
  writeInput(engine, dataset.kpi);
  engine.mmm_set_kpi(1);
  const p = engine.mmm_build(1, 0, 52, 0, 5, 0, 0, -1, 1);
  writeInput(engine, new Array(p).fill(0));
  engine.mmm_pool_chain(0);
  for (const horizon of [2e9, 2 ** 31 - 1]) {
    writeInput(engine, []);
    assert.equal(engine.mmm_forecast(horizon, 0, 0, 0), ERROR_INPUT);
    assert.equal(engine.mmm_held_out(horizon), ERROR_INPUT);
    assert.equal(engine.mmm_next_move(horizon, 0, 0), ERROR_INPUT);
    writeInput(engine, [0, 1]);
    assert.equal(engine.mmm_event_effect(horizon, 1, 0, 0), ERROR_INPUT);
  }
  writeInput(engine, []);
  assert.ok(engine.mmm_forecast(1000, 0, 0, 0) > 0);
});

test("what the glue fills in for a model that does not say is the engine's default", () => {
  const { firstWeekday, ...config } = glue.defaultConfig(engine, T, WEEKS_PER_YEAR);
  const channel = { variable: "media", effect: "roi", spend: dataset.spend[0], media: dataset.spend[0], frequency: null };
  const model = { kpi: dataset.kpi, controls: [], channels: [channel], periodsPerYear: WEEKS_PER_YEAR, config };
  const quickOf = (m) => {
    glue.build(engine, m);
    return glue.quick(engine);
  };
  const mode = quickOf(model);
  assert.deepEqual(mode, quickOf({ ...model, config: { ...config, firstWeekday } }));
  // Without a value per unit the KPI is in currency: the ROI is the contribution over the spend.
  const [{ contribution, roi }] = glue.summarise(engine, [{ draws: mode, divergent: 0 }], [1], T, 1).channels;
  const spend = dataset.spend[0].reduce((a, b) => a + b, 0);
  assert.ok(within(roi.mean, contribution.mean / spend, 1e-12));
});

test("a series of another length than the KPI is refused, though the lengths make up for each other", () => {
  const [spend, control] = [dataset.spend[0], dataset.kpi];
  const channel = { variable: "media", effect: "roi", spend, media: spend, frequency: null };
  const buildWith = (changed, controls = [control]) => glue.build(engine, { kpi: dataset.kpi, controls, channels: [{ ...channel, ...changed }], periodsPerYear: WEEKS_PER_YEAR });
  assert.ok(buildWith({}) > 0);
  assert.throws(() => buildWith({ spend: [...spend, 1], media: spend.slice(1) }), RangeError);
  assert.throws(() => buildWith({}, [control.slice(1)]), RangeError);
});

test("a value that is not a number is refused as one that is not known, never read as 0", () => {
  const spend = dataset.spend[0];
  const channel = { variable: "media", effect: "roi", spend, media: spend, frequency: null };
  const buildWith = (changed, kpi = dataset.kpi, controls = [dataset.kpi]) => glue.build(engine, { kpi, controls, channels: [{ ...channel, ...changed }], periodsPerYear: WEEKS_PER_YEAR });
  for (const value of [null, undefined, "3", "", true]) {
    const broken = (series) => series.map((v, t) => (t === 5 ? value : v));
    for (const refused of [
      () => buildWith({}, broken(dataset.kpi)),
      () => buildWith({}, dataset.kpi, [broken(dataset.kpi)]),
      () => buildWith({ spend: broken(spend) }),
      () => buildWith({ media: broken(spend) }),
      () => buildWith({ mediaHistory: broken(spend.slice(0, 8)) }),
    ]) {
      assert.throws(refused, { name: "EngineError", code: "data" }, String(value));
    }
    const p = buildWith({});
    glue.pool(engine, [{ draws: new Float64Array(p), divergent: 0 }]);
    const plan = { horizon: 2, controls: [[1, 1]], media: [[1, value]] };
    assert.throws(() => glue.forecast(engine, 1, 1, plan), { name: "EngineError", code: "plan" }, String(value));
  }
});

test("the whole numbers of a config are whole numbers an i32 holds", () => {
  const spend = dataset.spend[0];
  const model = { kpi: dataset.kpi, controls: [], channels: [{ variable: "media", effect: "roi", spend, media: spend, frequency: null }], periodsPerYear: WEEKS_PER_YEAR };
  const config = glue.defaultConfig(engine, T, WEEKS_PER_YEAR);
  for (const key of ["nKnots", "fourierOrder", "maxLag", "firstWeekday"]) {
    for (const value of [1.5, NaN, 2 ** 32 + 1, "2"]) {
      assert.throws(() => glue.build(engine, { ...model, config: { ...config, [key]: value } }), { name: "RangeError", message: new RegExp(key) });
    }
  }
});

test("a channel of an unknown variable or effect is refused", () => {
  const spend = dataset.spend[0];
  const channel = { variable: "media", effect: "roi", spend, media: spend, frequency: null };
  const buildWith = (changed) => glue.build(engine, { kpi: dataset.kpi, controls: [], channels: [{ ...channel, ...changed }], periodsPerYear: WEEKS_PER_YEAR });
  assert.ok(buildWith({}) > 0);
  for (const changed of [{ variable: "reach" }, { effect: "contribution" }, { effect: undefined }]) assert.throws(() => buildWith(changed), RangeError);
});

test("a refused build leaves no model, whether its arguments or its data are refused", () => {
  const { nKnots, fourierOrder, period, maxLag } = FIXTURE;
  const rebuild = (knots, lag) => engine.mmm_build(knots, fourierOrder, period, lag, NaN, NaN, NaN, -1, 1);
  for (const refused of [[0, maxLag], [nKnots, -1]]) {
    const n = build();
    assert.equal(call(engine, "mmm_quick", []).length, n);
    assert.ok(rebuild(...refused) < 0);
    assert.equal(engine.mmm_quick(), ERROR_INPUT);
  }
});

test("groups of media are set after the channels, and their prior moves the quick estimate", () => {
  const n = build();
  const config = FIXTURE;
  const rebuild = (rho) => engine.mmm_build(config.nKnots, config.fourierOrder, config.period, config.maxLag, 5, 0, rho, -1, 1);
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
  assert.equal(engine.mmm_push_control(1, 0), ERROR_INPUT);
  writeInput(engine, priors);
  assert.equal(engine.mmm_push_channel(0, 0, 0, 1, 0), ERROR_INPUT);
  // One period: a control and a channel are taken, and its constant KPI cannot be scaled.
  writeInput(engine, [5]);
  assert.equal(engine.mmm_set_kpi(1), 1);
  writeInput(engine, [1]);
  assert.equal(engine.mmm_push_control(1, 0), 1);
  writeInput(engine, [...priors, 1, 1, 0]);
  assert.equal(engine.mmm_push_channel(0, 2, 0, 1, 0), ERROR_INPUT);
  assert.equal(engine.mmm_push_channel(0, 0, 0, 1, 0), 1);
  assert.equal(engine.mmm_build(1, 0, 52, 0, 5, 0, 0, -1, 1), ERROR_SCALE);
  // One knot and no seasonality build; no knot, a negative order and a period of 0 do not.
  const n = build();
  const config = FIXTURE;
  const buildAs = (knots, order, period) => engine.mmm_build(knots, order, period, config.maxLag, 5, 0, 0, -1, 1);
  assert.equal(buildAs(1, config.fourierOrder, config.period), n - config.nKnots + 1);
  assert.equal(buildAs(config.nKnots, 0, config.period), n - 2 * config.fourierOrder);
  assert.equal(buildAs(0, config.fourierOrder, config.period), ERROR_INPUT);
  assert.equal(buildAs(config.nKnots, -1, config.period), ERROR_INPUT);
  assert.equal(buildAs(config.nKnots, config.fourierOrder, 0), ERROR_INPUT);
  // A default config for one period, and for one period a year.
  assert.equal(engine.mmm_default_config(1, WEEKS_PER_YEAR), 8);
  assert.equal(engine.mmm_default_config(T, 1), 8);
  // Fit metrics of one period; a holdout of one period.
  assert.deepEqual(Array.from(call(engine, "mmm_fit_metrics", [2, 1])).slice(1), [0.5, 0, 0.5]);
  writeInput(engine, []);
  assert.equal(engine.mmm_fit_metrics(), ERROR_INPUT);
  assert.throws(() => glue.fitMetrics(engine, [1, 2], [1]), RangeError);
  assert.equal(glue.holdoutLength(engine, [true]), 1);
  // A horizon of 0 periods, its plan as long as the controls' flags.
  pool([new Array(n).fill(0)]);
  writeInput(engine, new Array(dataset.controls.length).fill(0));
  assert.equal(engine.mmm_forecast(0, 0, 0, 0), ERROR_INPUT);
});

test("a model's firstWeekday gives the weekday columns when its config does not say", () => {
  const golden = readGolden("daily.json");
  const d = golden.dataset;
  const { firstWeekday, ...config } = camelKeys(d.config);
  const model = { kpi: d.kpi, controls: [], channels: [], periodsPerYear: 365.25, config };
  const without = glue.build(engine, model);
  assert.equal(glue.build(engine, { ...model, firstWeekday }), without + 6);
  // So does a model without a config, whose defaults have none.
  const { config: _, ...plain } = model;
  assert.equal(glue.build(engine, { ...plain, firstWeekday }), glue.build(engine, plain) + 6);
  assert.equal(glue.configOf(engine, { ...plain, firstWeekday }, d.kpi.length).firstWeekday, firstWeekday);
  // The config, when it says, wins.
  assert.equal(glue.build(engine, { ...model, config: { ...config, firstWeekday: -1 }, firstWeekday }), without);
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
