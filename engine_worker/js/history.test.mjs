// Models with media before the KPI through the wasm-gc entry (MODEL.md "Media before the KPI").
//   node --test engine_worker/js/history.test.mjs
import assert from "node:assert/strict";
import { test } from "node:test";
import { ERRORS } from "./codes.mjs";
import * as glue from "./engine.mjs";
import { call, writeInput } from "./host.mjs";
import { C, T, closeSummary, dataset, engine, nationalSeries, snake, withHistory } from "./testing.mjs";

const { input: ERROR_INPUT } = ERRORS;

test("models with media before the KPI are those of history.json: the quick estimate, the results within 1e-10 and the inputs' flags", () => {
  for (const name of ["weekly_3ch", "weekly_mixed", "geo_small"]) {
    const { golden, model } = withHistory(name);
    glue.build(engine, model);
    glue.quick(engine).forEach((v, i) => assert.ok(Math.abs(v - golden.quick.theta[i]) <= (model.population ? 1e-2 : 1e-3), `${name} ${i}`));
    const T = nationalSeries(model.kpi).length;
    const C = model.channels.length;
    const found = glue.summarise(engine, [{ draws: golden.draws.flat(), divergent: 0 }], golden.multipliers, T, C);
    assert.equal(found.run.mediaHistory, golden.history);
    const same = (got, want, at) => assert.ok(closeSummary(got, want, at, 1e-10), name);
    const want = golden.results;
    found.contributions.forEach((series, i) => series.forEach((s, t) => same(s, want.contributions, (v) => v[t][i])));
    found.channels.forEach((c, i) => {
      for (const key of ["contribution", "roi", "share", "marginalRoi"]) same(c[key], want[snake(key)], (v) => v[i]);
      c.responseCurve.forEach((s, k) => same(s, want.response_curves, (v) => v[i][k]));
      // The flags from the inputs read the periods of the KPI only.
      if (golden.data_flags) assert.equal(c.reliability.activePeriods, golden.data_flags.channels[i].active_periods);
      else assert.equal(c.reliability.activePeriods, model.channels[i].media.filter((v) => v > 0).length);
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
    return engine.mmm_push_channel(0, 0, 0, 1, history);
  };
  writeInput(engine, dataset.kpi);
  engine.mmm_set_kpi(1);
  assert.equal(push(-1, 0), ERROR_INPUT);
  assert.equal(push(2, 3), ERROR_INPUT);
  assert.equal(push(2), 1);
  assert.equal(push(3), ERROR_INPUT);
  assert.equal(push(2), 2);
  // A new dataset takes its own.
  writeInput(engine, dataset.kpi);
  engine.mmm_set_kpi(1);
  assert.equal(push(3), 1);
  const { model } = withHistory("geo_small");
  const rows = { ...model, channels: model.channels.map((c, i) => (i === 0 ? { ...c, mediaHistory: c.mediaHistory.slice(1) } : c)) };
  assert.throws(() => glue.build(engine, rows), RangeError);
});
