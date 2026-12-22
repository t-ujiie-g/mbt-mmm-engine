// The country's series of a geo model against the reference's, and what the package's helpers make
// of one. The calls to the workers are checked in Chromium (bench/checks/chromium_geo.mjs).
import assert from "node:assert/strict";
import { test } from "node:test";
import { readGeoDataset, readGolden } from "../../bench/lib/harness.mjs";
import { evaluateEvent } from "../src/event.ts";
import { GeoModelError, groupModel, isGeoModel, isGeoTable, mediaModel, modelOf, nationalFrequency, nationalSeries, type GeoModel, type PreparedGeoTable, type PreparedTable } from "../src/index.ts";
import { actualPlan, sliceModel } from "../src/model.ts";

// Two geos and three periods: a channel per geo, one of reach and frequency, and a national one.
const TABLE: PreparedGeoTable = {
  geos: ["__proto__", "大阪"],
  population: [3, 1],
  period: "day",
  periods_per_year: 365.25,
  starts: [0, 1, 2],
  kpi: [
    [10, 20, 30],
    [1, 2, 3],
  ],
  channels: [
    { name: "search", variable: "media", effect: "roi", spend: [[1, 2, 3], [4, 5, 6]], media: [[1, 2, 3], [4, 5, 6]], media_history: [], frequency: null, frequency_history: null, flags: ["no_search_volume"], delivery_without_spend: [], spend_without_delivery: [] },
    { name: "video", variable: "reach_frequency", effect: "roi", spend: [[1, 1, 0], [1, 1, 0]], media: [[10, 30, 0], [30, 10, 0]], media_history: [], frequency: [[1, 2, 0], [3, 4, 0]], frequency_history: [], flags: [], delivery_without_spend: [], spend_without_delivery: [] },
    { name: "tv", variable: "media", effect: "roi", spend: [8, 0, 4], media: [8, 0, 4], media_history: [], frequency: null, frequency_history: null, flags: ["national_only"], delivery_without_spend: [], spend_without_delivery: [] },
  ],
  controls: [
    { name: "temperature", values: [[5, 6, 7], [8, 9, 10]] },
    { name: "holiday", values: [0, 1, 0] },
  ],
  left_out: [],
  dropped_days: [],
  spread: [],
  overlap_days: [],
};
const MODEL: GeoModel = modelOf(TABLE, { kpiValue: 2 });

test("the model of a geo table has its rows and populations, and no name of a geo", () => {
  assert.ok(isGeoTable(TABLE) && isGeoModel(MODEL));
  assert.deepEqual([MODEL.kpi, MODEL.population, MODEL.kpiValue, MODEL.firstWeekday], [TABLE.kpi, [3, 1], 2, 3]);
  assert.deepEqual(MODEL.controls, TABLE.controls.map((c) => c.values));
  assert.deepEqual(MODEL.channels.map((c) => c.flags), [["no_search_volume"], [], ["national_only"]]);
  assert.equal(JSON.stringify(MODEL).includes("大阪"), false);
  // A national table keeps its model: no population, one row.
  const { geos: _geos, population: _population, ...rest } = TABLE;
  const national = { ...rest, kpi: [1, 2, 3], channels: [], controls: [] } as PreparedTable;
  assert.equal(isGeoTable(national), false);
  assert.equal(isGeoModel(modelOf(national)), false);
  assert.equal("population" in modelOf(national), false);
});

test("a series of the country is the sum over the geos, a national one itself, a frequency its exposures over its reach", () => {
  assert.deepEqual(nationalSeries(TABLE.kpi), [11, 22, 33]);
  assert.deepEqual(nationalSeries(Float64Array.of(1, 2)), [1, 2]);
  const { media, frequency } = TABLE.channels[1];
  // (10 x 1 + 30 x 3) / 40, (30 x 2 + 10 x 4) / 40, and no reach in the last period.
  assert.deepEqual(nationalFrequency(media, frequency!), [2.5, 2.5, 0]);
  assert.deepEqual(nationalFrequency([5, 0], [1.1, 0]), [1.1, 0]);
});

test("a geo model cut to periods is cut in every geo, as plain arrays", () => {
  const cut = sliceModel({ ...MODEL, kpi: MODEL.kpi.map((row) => Float64Array.from(row)) }, 1);
  assert.deepEqual(cut.kpi, [[20, 30], [2, 3]]);
  assert.deepEqual(cut.controls, [[[6, 7], [9, 10]], [1, 0]]);
  assert.deepEqual(cut.channels.map((c) => c.media), [[[2, 3], [5, 6]], [[30, 0], [10, 0]], [0, 4]]);
  assert.deepEqual(cut.channels.map((c) => c.frequency), [null, [[2, 0], [4, 0]], null]);
  assert.deepEqual(cut.population, [3, 1]);
});

test("the held-out periods of the geo datasets make the country's plan of geo_results.json", () => {
  for (const name of ["geo_small", "geo_skewed"]) {
    const d = readGeoDataset(name, readGolden("geo.json")[name]);
    const { holdout } = readGolden("geo_results.json")[name].fit;
    const model = { kpi: d.kpi, population: d.population, controls: d.controls, channels: d.channels.map((c: object, i: number) => ({ ...c, spend: d.spend[i], media: d.media[i], frequency: d.frequency[i] })) } as unknown as GeoModel;
    const plan = actualPlan(sliceModel(model, d.kpi[0].length - holdout.length));
    assert.equal(plan.horizon, holdout.length);
    const close = (got: number, want: number) => Math.abs(got - want) <= 1e-12 * Math.abs(want);
    holdout.media.forEach((row: number[], t: number) => row.forEach((v, i) => assert.ok(close(plan.media[i][t], v), `${name} media ${i} ${t}`)));
    holdout.frequency.forEach((row: number[], t: number) => row.forEach((v, i) => assert.ok(close(plan.frequency[i]![t], v), `${name} frequency ${i} ${t}`)));
    // A control per geo cannot be planned for the country: it is at its mean.
    assert.deepEqual(plan.controls.map((c) => c === null), d.controls.map((c: unknown[]) => Array.isArray(c[0])));
  }
});

test("a group of a geo model is the sum of its media in each geo, a national medium given by population", () => {
  const spends = (groupOf: number[]) => groupModel(MODEL, { groupOf, names: ["group"] }).channels.map((c) => [c.name, c.spend, c.flags]);
  // tv is 8, 0, 4 for the country: 3/4 of it in the first geo.
  assert.deepEqual(spends([0, -1, 0])[0], ["group", [[7, 2, 6], [6, 5, 7]], ["no_search_volume"]]);
  assert.deepEqual(spends([0, 0, -1])[0], ["group", [[2, 3, 3], [5, 6, 6]], ["no_search_volume"]]);
  // A group of national media alone stays national, and says so.
  assert.deepEqual(spends([-1, -1, 0])[0], ["group", [8, 0, 4], ["national_only"]]);
  const grouped = groupModel(MODEL, { groupOf: [0, -1, 0], names: ["group"] });
  assert.deepEqual([grouped.channels.length, grouped.channels[0].media, grouped.population], [2, grouped.channels[0].spend, [3, 1]]);
  assert.deepEqual(mediaModel(MODEL, { groupOf: [0, -1, 0], names: ["group"] }).channels.map((c) => c.group), [0, undefined, 0]);
});

test("the media before the KPI of a geo table reaches the model, its first periods and its groups", () => {
  const histories = [[[1, 2], [3, 4]], [[5, 5], [6, 6]], [8, 0]];
  const frequencies = [null, [[1, 1], [2, 2]], null];
  const channels = TABLE.channels.map((c, i) => ({ ...c, media_history: histories[i], frequency_history: frequencies[i] }));
  const model = modelOf({ ...TABLE, channels });
  assert.deepEqual(model.channels.map((c) => c.mediaHistory), histories);
  assert.deepEqual(model.channels.map((c) => c.frequencyHistory), frequencies);
  assert.deepEqual(sliceModel(model, 0, 2).channels.map((c) => c.mediaHistory), histories);
  assert.deepEqual(sliceModel(model, 0, 2).channels[1].frequencyHistory, frequencies[1]);
  assert.deepEqual(sliceModel(model, 1).channels.map((c) => c.mediaHistory), [undefined, undefined, undefined]);
  const history = (groupOf: number[]) => groupModel(model, { groupOf, names: ["group"] }).channels[0].mediaHistory;
  // tv is 8, 0 for the country, 3/4 of it in the first geo; video's variable is not its spend.
  assert.deepEqual(history([0, -1, 0]), [[7, 2], [5, 4]]);
  assert.deepEqual(history([-1, 0, 0]), [[6, 0], [2, 0]]);
  assert.deepEqual(history([-1, -1, 0]), [8, 0]);
});

test("the evaluation of an event refuses a geo model by name, before any run", async () => {
  const engine = { call: () => assert.fail("called"), sample: () => assert.fail("sampled") };
  const refused = evaluateEvent(engine as never, MODEL as never, { first: 8, days: 1 }, { seed: 1 });
  await assert.rejects(refused, (e) => e instanceof GeoModelError && e.name === "GeoModelError" && e.call === "evaluateEvent" && /country/.test(e.message));
});
