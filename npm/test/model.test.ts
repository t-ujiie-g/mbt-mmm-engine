import assert from "node:assert/strict";
import { test } from "node:test";
import { isoDay, isoMonth, weekdayOf } from "../src/days.ts";
import { modelOf, monthSpans, movedWithEvent } from "../src/index.ts";
import { labelsOf, plain, resultsOf, sliceModel } from "../src/model.ts";
import type { GeoModel, Model, PreparedTable, Results } from "../src/types.ts";

// A table of `period`s from day `first` (days since 1970-01-01) with one channel.
const table = (period: "day" | "week", first: number): PreparedTable => {
  const step = period === "day" ? 1 : 7;
  const starts = Array.from({ length: 10 }, (_, i) => first + step * i);
  return {
    period,
    periodsPerYear: period === "day" ? 365.25 : 365.25 / 7,
    starts,
    kpi: starts.map((_, i) => 100 + i),
    channels: [{ name: "tv", variable: "media", effect: "roi", spend: starts.map(() => 5), media: starts.map(() => 5), frequency: null, flags: [], deliveryWithoutSpend: [], spendWithoutDelivery: [] }],
    controls: [],
    mediators: [],
    leftOut: [],
    droppedDays: [],
    spread: [],
    overlapDays: [],
  } as unknown as PreparedTable;
};

test("a model of days carries the weekday of its first day, a model of weeks none", () => {
  // 1970-01-01 was a Thursday (3); 2026-07-01 (day 20635) a Wednesday (2); day -1 a Wednesday.
  assert.equal(modelOf(table("day", 0)).firstWeekday, 3);
  assert.equal(modelOf(table("day", 20635)).firstWeekday, 2);
  assert.equal(modelOf(table("day", -1)).firstWeekday, 2);
  assert.equal("firstWeekday" in modelOf(table("week", 20636)), false);
});

test("the months of a table hold the periods that start in them", () => {
  // 2026-01-05 (day 20458) is a Monday: weeks to 2026-03-02.
  const starts = Array.from({ length: 9 }, (_, i) => 20458 + 7 * i);
  assert.deepEqual(monthSpans({ starts }), [
    { name: "2026-01", first: 0, periods: 4 },
    { name: "2026-02", first: 4, periods: 4 },
    { name: "2026-03", first: 8, periods: 1 },
  ]);
  assert.deepEqual(monthSpans({ starts: [] }), []);
});

test("a control moved with an event from a change of its multiplier by 5%, either way", () => {
  const cases: [number, number, boolean][] = [[2, 2.11, true], [2.11, 2, true], [2, 2.09, false], [2.09, 2, false], [1, 1.05, true], [2, 2, false]];
  for (const [multiplier, usual, moved] of cases) assert.equal(movedWithEvent(multiplier, usual), moved, `${multiplier} ${usual}`);
  for (const bad of [NaN, Infinity, 0, -1]) {
    assert.equal(movedWithEvent(2, bad), false);
    assert.equal(movedWithEvent(bad, 2), false);
  }
});

test("a model cut to periods keeps every series of those periods, as plain arrays", () => {
  const m = modelOf(table("week", 20636));
  const cut = sliceModel(m, 2, 5);
  assert.deepEqual(cut.kpi, [102, 103, 104]);
  assert.deepEqual(cut.channels[0].spend, [5, 5, 5]);
  assert.equal(cut.channels[0].frequency, null);
  assert.deepEqual(sliceModel({ ...m, controls: [Float64Array.from(m.kpi)] }, 8).controls, [[108, 109]]);
  assert.deepEqual(plain(m).kpi, Array.from(m.kpi));
  // The media before the KPI stays with the first period.
  const past = { ...m, channels: m.channels.map((c) => ({ ...c, mediaHistory: Float64Array.of(1, 2) })) };
  assert.deepEqual(sliceModel(past, 0, 5).channels[0].mediaHistory, [1, 2]);
  assert.equal(sliceModel(past, 2, 5).channels[0].mediaHistory, undefined);
});

test("a model of a UI framework's proxies is made plain for a message, all the way down", () => {
  const reactive = <T extends object>(target: T): T => new Proxy(target, { get: (of, key, self) => { const v = Reflect.get(of, key, self); return typeof v === "object" && v !== null ? reactive(v) : v; } });
  const flags = ["reported_outcome"];
  const priors = { roiMu: 0, roiSd: 1 };
  const config = { nKnots: 1, fourierOrder: 0, period: 52, maxLag: 1 };
  const channel = { name: "tv", variable: "media", effect: "roi", spend: [[1, 2]], media: [[1, 2]], frequency: null, flags, priors };
  const mediator = { name: "searches", series: [[3, 4]], movedBy: [0], movers: [channel], priors };
  const model = { kpi: [[5, 6]], recorded: [true, false], controls: [[7, 8]], channels: [channel], mediators: [mediator], periodsPerYear: 52, config, population: [9], controlsPerCapita: [false], controlsMean: [true] };
  assert.throws(() => structuredClone(reactive(model)));
  const sent = JSON.parse(JSON.stringify(structuredClone(plain(reactive(model as unknown as GeoModel)))));
  assert.deepEqual(sent, model);
});

test("a table with a gap in the record tells its model, and a cut model keeps the flags of its periods while one is false", () => {
  const gapped = table("week", 20636);
  assert.equal("recorded" in modelOf(gapped), false);
  assert.equal("recorded" in modelOf({ ...gapped, recorded: gapped.starts.map(() => true) }), false);
  const recorded = gapped.starts.map((_, t) => t !== 3);
  const m = modelOf({ ...gapped, recorded });
  assert.deepEqual(plain(m).recorded, recorded);
  assert.deepEqual(sliceModel(m, 2, 5).recorded, [true, false, true]);
  assert.equal("recorded" in sliceModel(m, 4), false);
  const ofGeos = { ...gapped, geos: ["north", "south"], population: [1, 2], kpi: [gapped.kpi, gapped.kpi], controls: [], recorded };
  assert.deepEqual(modelOf(ofGeos as never).recorded, recorded);
  assert.equal("recorded" in modelOf({ ...ofGeos, recorded: recorded.map(() => true) } as never), false);
});

test("days since 1970-01-01 read as dates, months and days of the week", () => {
  assert.equal(isoDay(0), "1970-01-01");
  assert.equal(isoDay(20635), "2026-07-01");
  assert.equal(isoMonth(20635), "2026-07");
  assert.deepEqual([0, 4, -1, -4].map(weekdayOf), [3, 0, 2, 6]);
});

test("the results of a run are read with the model of its channels and mediators only", () => {
  const named = (names: string[]) => names.map((name) => ({ name }));
  const model = { channels: named(["a", "b"]), mediators: named(["m"]) } as unknown as Model;
  const run = (channels: string[], mediators: string[]) => ({ results: { channels: channels.map((name) => ({ name, reliability: { label: name === "a" ? "high" : "low" } })), mediators: named(mediators) } as unknown as Results });
  const its = run(["a", "b"], ["m"]);
  assert.equal(resultsOf(model, its), its.results);
  assert.deepEqual(labelsOf(model, its), ["high", "low"]);
  for (const other of [run(["b", "a"], ["m"]), run(["a"], ["m"]), run(["a", "b"], []), run(["a", "b"], ["n"])]) assert.throws(() => labelsOf(model, other), RangeError);
});
