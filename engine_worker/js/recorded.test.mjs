// Models of a KPI with periods without a record through the wasm-gc entry (MODEL.md "Periods without
// a record"), against recorded.json.
//   node --test engine_worker/js/recorded.test.mjs
import assert from "node:assert/strict";
import { test } from "node:test";
import { WEEKS_PER_YEAR, fixtureConfig, readGolden } from "../../bench/lib/harness.mjs";
import { ERRORS } from "./codes.mjs";
import * as glue from "./engine.mjs";
import { writeInput } from "./host.mjs";
import { closeSummary, describedOf, engine, geoSmall, modelOf, nationalSeries, snake, within } from "./testing.mjs";

const golden = readGolden("recorded.json");
const { recorded } = golden;
const DATASETS = ["weekly_3ch", "weekly_mixed"];
const year = WEEKS_PER_YEAR;
const close = (got, want, at) => assert.ok(closeSummary(got, want, at, 1e-10));
const pooled = (draws) => [{ draws: draws.flat(), divergent: 0 }];

// A dataset of recorded.json with its KPI null, as JSON writes it, where there is no record.
function gapped(name) {
  const { d, config } = describedOf(name);
  return { ...modelOf(d, config), kpi: d.kpi.map((y, t) => (recorded[t] ? y : null)), recorded };
}

test("the quick estimate, the results and the spans with periods without a record are recorded.json's", () => {
  for (const name of DATASETS) {
    const model = gapped(name);
    glue.build(engine, model);
    glue.quick(engine).forEach((v, i) => assert.ok(Math.abs(v - golden.quick[name].theta[i]) <= 1e-3, `${name} ${i}`));
    const want = golden.results[name];
    const C = model.channels.length;
    const found = glue.summarise(engine, pooled(want.draws), want.multipliers, recorded.length, C);
    found.baseline.forEach((s, t) => close(s, want.baseline, (v) => v[t]));
    found.contributions.forEach((series, i) => series.forEach((s, t) => close(s, want.contributions, (v) => v[t][i])));
    found.channels.forEach((c, i) => {
      for (const key of ["contribution", "roi", "share", "marginalRoi"]) close(c[key], want[snake(key)], (v) => v[i]);
      const flags = golden.inputs[name].data_flags.channels[i];
      assert.equal(c.reliability.activePeriods, flags.active_periods);
      assert.ok(within(c.reliability.variation, flags.variation, 1e-9));
      for (const flag of flags.flags) assert.ok(c.reliability.flags.includes(flag), `${name} ${i} ${flag}`);
    });
    assert.ok(within(found.run.pointsPerEffect, golden.inputs[name].data_flags.points_per_effect, 1e-12));
    const spans = golden.spans[name];
    glue.poolRun(engine, model, pooled(spans.draws));
    glue.spans(engine, C, spans.spans).forEach((span, k) => {
      const of = spans.spans[k];
      assert.ok(within(span.kpi, of.kpi, 1e-12));
      close(span.baseline, of.baseline, (v) => v);
      span.channels.forEach((c, i) => {
        for (const key of ["contribution", "activity", "roi", "share"]) close(c[key], of[key], (v) => v[i]);
      });
    });
  }
});

test("the fit and the length of the holdout read the periods with a record", () => {
  for (const name of DATASETS) {
    const want = golden.fit[name];
    glue.poolRun(engine, gapped(name), pooled(want.draws));
    const { fitted, metrics } = glue.fit(engine, recorded.length);
    want.fitted.forEach((v, t) => assert.ok(within(fitted[t], v, 1e-10)));
    for (const key of ["r2", "mape", "mapeExcluded", "wmape"]) assert.ok(within(metrics[key], want.in_sample[snake(key)], 1e-10), key);
    assert.equal(glue.holdoutLength(engine, recorded), want.holdout.length);
  }
  writeInput(engine, [1, 0.5]);
  assert.equal(engine.mmm_holdout_length(), ERRORS.input);
});

test("the checks of the data read the periods with a record, told or as nulls of the KPI", () => {
  for (const name of DATASETS) {
    const want = golden.inputs[name];
    const { kpi, channels } = gapped(name);
    const media = channels.map((c) => Array.from(c.media));
    [kpi, ...media].forEach((series, i) => assert.ok(within(glue.calendarShare(engine, series, year, recorded), want.calendar_shares[i], 1e-9), `${name} ${i}`));
    const seasons = glue.seasonOverlaps(engine, kpi, media, year, recorded);
    seasons.forEach((s, i) => assert.equal(s.overlaps, want.data_flags.channels[i].flags.includes("seasonal_overlap")));
    assert.deepEqual(glue.seasonOverlaps(engine, kpi, media, year), seasons);
    const of = glue.controlCorrelations(engine, kpi, want.controls, recorded);
    of.forEach((c, k) => assert.ok(within(c.correlation, want.control_correlations[k], 1e-9)));
    assert.deepEqual(of.flatMap((c, k) => (c.kpiLike ? [k] : [])), want.kpi_like);
    const runs = want.peaks.map(([first, length]) => ({ first, length }));
    assert.deepEqual(glue.recurringPeaks(engine, want.peaks_kpi, year, recorded), runs);
    assert.deepEqual(glue.recurringPeaks(engine, want.peaks_kpi, year), runs);
  }
});

test("a full funnel whose sales alone have periods without a record is recorded.json's within 1e-10", () => {
  const { dataset, moved_by, draws, multipliers, results } = golden.funnel;
  const [outcome, ...its] = readGolden("funnel.json")[dataset].map(({ inputs }) => ({
    kpi: inputs.kpi[0],
    controls: inputs.controls,
    channels: inputs.specs.map(({ variable = "media", effect = "roi", ...priors }, i) => ({
      variable,
      effect,
      priors: { ...glue.defaultPriors(engine, variable), ...priors },
      spend: inputs.spend[i],
      media: inputs.media[i],
      frequency: inputs.frequency[i],
    })),
    periodsPerYear: year,
    config: fixtureConfig(inputs.kpi[0].length, year),
  }));
  const mediators = its.map((model, j) => ({ model, movedBy: moved_by[j], chains: pooled(draws[1 + j]) }));
  glue.poolRun(engine, { ...outcome, recorded }, [], mediators);
  const C = outcome.channels.length - its.length;
  const found = glue.summarise(engine, pooled(draws[0]), multipliers, recorded.length, C, its.length);
  found.channels.forEach((c, i) => {
    for (const key of ["contribution", "roi", "share"]) close(c[key], results[key], (v) => v[i]);
  });
  close(found.baselineShare, results.baseline_share, (v) => v);
});

test("the results, the spans and the fit of a model of geos with periods without a record are recorded.json's", () => {
  const { recorded, results: want } = golden.geo;
  const { d, model } = geoSmall();
  const gapped = { ...model, kpi: d.kpi.map((row) => row.map((y, t) => (recorded[t] ? y : null))), recorded };
  const C = model.channels.length;
  glue.poolRun(engine, gapped, pooled(want.draws));
  const found = glue.summarise(engine, [], want.multipliers, recorded.length, C);
  found.channels.forEach((c, i) => {
    for (const key of ["contribution", "roi", "share", "marginalRoi"]) close(c[key], want.results[snake(key)], (v) => v[i]);
    const flags = want.data_flags.channels[i];
    assert.ok(within(c.reliability.pointsPerEffect, flags.points_per_effect, 1e-9));
    for (const flag of flags.flags) assert.ok(c.reliability.flags.includes(flag), `${i} ${flag}`);
  });
  glue.spans(engine, C, want.spans).forEach((span, k) => {
    const of = want.spans[k];
    assert.ok(within(span.kpi, of.kpi, 1e-12));
    span.channels.forEach((c, i) => {
      for (const key of ["contribution", "roi", "share"]) close(c[key], of[key], (v) => v[i]);
    });
  });
  const { fitted, metrics } = glue.fit(engine, recorded.length);
  want.fit.fitted.forEach((v, t) => assert.ok(within(fitted[t], v, 1e-10)));
  for (const key of ["r2", "mape", "mapeExcluded", "wmape"]) assert.ok(within(metrics[key], want.fit.in_sample[snake(key)], 1e-10), key);
  assert.deepEqual(want.kpi, nationalSeries(d.kpi).map((y, t) => (recorded[t] ? y : null)));
});

test("flags that do not fit the KPI are refused, a KPI missing without them, and the same of geos", () => {
  const model = gapped("weekly_3ch");
  const { recorded: _, ...untold } = model;
  const { model: geo } = geoSmall();
  const T = geo.kpi[0].length;
  for (const refused of [untold, { ...model, recorded: recorded.slice(1) }, { ...model, recorded: recorded.map(() => false) }, { ...geo, recorded: new Array(T - 1).fill(true) }, { ...geo, recorded: new Array(T).fill(false) }]) {
    assert.throws(() => glue.build(engine, refused), { code: "data" });
  }
  // A KPI that never changes in the periods with a record.
  assert.throws(() => glue.build(engine, { ...model, kpi: model.kpi.map((y, t) => (recorded[t] ? 7 : t)) }), { code: "scale" });
  assert.throws(() => glue.build(engine, { ...model, recorded: [] }), { code: "input" });
  writeInput(engine, [1, 2]);
  assert.equal(engine.mmm_set_recorded(), ERRORS.input);
  // Every period recorded is the model without the flags.
  const whole = modelOf(describedOf("weekly_3ch").d, describedOf("weekly_3ch").config);
  glue.build(engine, whole);
  const plain = glue.quick(engine);
  glue.build(engine, { ...whole, recorded: whole.kpi.map(() => true) });
  assert.deepEqual(glue.quick(engine), plain);
});
