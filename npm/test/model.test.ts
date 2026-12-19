import assert from "node:assert/strict";
import { test } from "node:test";
import { isIsoDay, isoDay, isoMonth, weekdayOf } from "../src/days.ts";
import { modelOf, monthSpans, movedWithEvent } from "../src/index.ts";
import { plain, sliceModel } from "../src/model.ts";
import type { PreparedTable } from "../src/types.ts";
import { model as readModel } from "../src/validate.ts";

// A table of `period`s from day `first` (days since 1970-01-01) with one channel.
const table = (period: "day" | "week", first: number): PreparedTable => {
  const step = period === "day" ? 1 : 7;
  const starts = Array.from({ length: 10 }, (_, i) => first + step * i);
  return {
    period,
    periods_per_year: period === "day" ? 365.25 : 365.25 / 7,
    starts,
    kpi: starts.map((_, i) => 100 + i),
    channels: [{ name: "tv", variable: "media", effect: "roi", spend: starts.map(() => 5), media: starts.map(() => 5), frequency: null, flags: [], delivery_without_spend: [], spend_without_delivery: [] }],
    controls: [],
    left_out: [],
    dropped_days: [],
    spread: [],
    overlap_days: [],
  } as unknown as PreparedTable;
};

test("a model of days carries the weekday of its first day, a model of weeks none", () => {
  // 1970-01-01 was a Thursday (3); 2026-07-01 (day 20635) a Wednesday (2); day -1 a Wednesday.
  assert.equal(modelOf(table("day", 0)).firstWeekday, 3);
  assert.equal(modelOf(table("day", 20635)).firstWeekday, 2);
  assert.equal(modelOf(table("day", -1)).firstWeekday, 2);
  assert.equal("firstWeekday" in modelOf(table("week", 20636)), false);
});

test("a stored model keeps its first weekday and refuses one out of range", () => {
  const m = JSON.parse(JSON.stringify(modelOf(table("day", 20635))));
  assert.equal(readModel(m).firstWeekday, 2);
  for (const bad of [7, -1, 1.5, "2"]) assert.throws(() => readModel({ ...m, firstWeekday: bad }), String(bad));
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
});

test("days since 1970-01-01 read as dates, months and days of the week", () => {
  assert.equal(isoDay(0), "1970-01-01");
  assert.equal(isoDay(20635), "2026-07-01");
  assert.equal(isoMonth(20635), "2026-07");
  assert.deepEqual([0, 4, -1, -4].map(weekdayOf), [3, 0, 2, 6]);
  for (const day of ["2024-02-29", "1900-01-01", "2200-12-31"]) assert.ok(isIsoDay(day), day);
  for (const text of ["2023-02-29", "2026-13-01", "2026-00-10", "2026-1-01", "0050-01-01", "2026-01-01T00:00", ""]) assert.ok(!isIsoDay(text), text);
});
