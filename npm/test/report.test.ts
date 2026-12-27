import assert from "node:assert/strict";
import { test } from "node:test";
import { startAfter } from "../src/days.ts";
import { FLAG_EXPLANATIONS } from "../src/explanations.ts";
import { modelOf } from "../src/model.ts";
import { toReport } from "../src/report.ts";
import type { Layered } from "../src/layers.ts";
import type { ReportInput } from "../src/report-types.ts";
import type { PreparedGeoTable } from "../src/types.ts";
import { ENGINE_VERSION } from "../src/version.ts";

const s = (v: number) => ({ mean: v, q05: v - 1, q50: v, q95: v + 1 });
const NONE = { mean: NaN, q05: NaN, q50: NaN, q95: NaN };
const channelOf = (name: string, spend: number[] | number[][]) => ({ name, variable: "media", effect: "roi", spend, media: spend, mediaHistory: [], frequency: null, frequencyHistory: null, flags: [], deliveryWithoutSpend: [], spendWithoutDelivery: [] });
const DAY = Date.UTC(2025, 11, 1) / 86_400_000;

// Two regions, three months over a year's end, a regional channel, a national one without spend, a mediator.
const table = {
  geos: ["東京", "大阪"],
  population: [2, 1],
  period: "month",
  periodsPerYear: 12,
  starts: [DAY, DAY + 31, DAY + 62],
  kpi: [[0.1, 20, 30], [0.2, 2, 3]],
  channels: [channelOf("search", [[1, 2, 3], [4, 5, 6]]), channelOf("posts", [0, 0, 0])],
  controls: [{ name: "price", values: [[1, 2, 3], [1, 2, 3]], mean: true }],
  mediators: [{ name: "visits", values: [[1, 2, 3], [1, 2, 3]], history: [], movedBy: ["search"] }],
  leftOut: [],
} as unknown as PreparedGeoTable;

const part = (v: number, flags: string[]) => ({ label: "medium", flags, contribution: s(v), share: s(0.5), roi: s(2) });
const channelResults = (name: string, label: string, flags: string[], roi: object, parts: object | null) => ({
  name, contribution: s(123.456789), share: s(0.5), roi, marginalRoi: roi, responseCurve: [s(0), s(10)], reliability: { label, flags }, parts,
});
const run = {
  results: {
    multipliers: [0, 2],
    baseline: [s(1), s(2), s(3)],
    contributions: [[s(4), s(5), s(6)], [s(7), s(8), s(9)]],
    baselineShare: s(0.25),
    channels: [
      channelResults("search", "low", ["wide_interval", "season_unchecked"], s(2), { direct: part(3, ["small_effect"]), mediators: [part(4, ["wide_interval"])] }),
      channelResults("posts", "medium", [], NONE, null),
    ],
    mediators: [{ name: "visits", own: [s(1), s(1), s(1)], ownTotal: s(3), reliability: { label: "high", flags: [] } }],
    run: { dataLevel: "medium", pointsPerEffect: 6.54321987, divergent: 1, draws: 8, flags: ["season_unchecked"], kpiLikeControls: [0], mediaHistory: [] },
    layers: { groups: [], channels: [], all: { roi: s(1.5), label: "low" } },
  },
} as unknown as ReportInput["run"];
const input: ReportInput = { table, model: modelOf(table, { kpiValue: 5 }), run, options: { seed: 7, draws: 4 } };
const e = (v: number) => ({ mean: v, q05: v - 1, q50: v, q95: v + 1 });

test("a report names, dates and labels what a run gives, with the country's series, and null for no value", () => {
  const report = toReport(input);
  assert.deepEqual(JSON.parse(JSON.stringify(report)), report);
  assert.deepEqual([report.schemaVersion, report.engineVersion], [1, ENGINE_VERSION]);
  assert.deepEqual(report.sampler, { seed: 7, chains: 4, warmup: 1000, draws: 4, targetAccept: 0.99 });
  assert.deepEqual(report.data, { period: "month", periods: 3, start: "2025-12-01", end: "2026-02-28", gaps: [], kpi: 55.3, kpiValue: 5, spend: 21, regions: ["東京", "大阪"], controls: ["price"] });
  assert.deepEqual(report.run, { dataLevel: "medium", pointsPerEffect: 6.54322, divergent: 1, draws: 8, flags: ["season_unchecked"], kpiLikeControls: ["price"] });
  assert.deepEqual(report.total, { roi: { mean: 1.5, q05: 0.5, q50: 1.5, q95: 2.5 }, label: "low", baselineShare: { mean: 0.25, q05: -0.75, q50: 0.25, q95: 1.25 } });
  const [search, posts] = report.channels;
  assert.deepEqual(search.contribution, { mean: 123.457, q05: 122.457, q50: 123.457, q95: 124.457 });
  assert.deepEqual([search.name, search.label, search.flags, search.spend], ["search", "low", ["wide_interval", "season_unchecked"], 21]);
  assert.deepEqual(search.responseCurve, [{ multiplier: 0, spend: 0, contribution: e(0) }, { multiplier: 2, spend: 42, contribution: e(10) }]);
  assert.deepEqual([search.parts!.direct.contribution, search.parts!.mediators.map((m) => [m.name, m.label, m.contribution])], [e(3), [["visits", "medium", e(4)]]]);
  assert.deepEqual([report.groups, search.group, search.tradesOffWith], [[], null, null]);
  assert.deepEqual([posts.spend, posts.roi, posts.marginalRoi, posts.parts], [0, null, null, null]);
  assert.deepEqual(report.mediators, [{ name: "visits", label: "high", flags: [], own: e(3) }]);
  assert.deepEqual(report.periods[1], {
    start: "2026-01-01",
    recorded: true,
    kpi: 22,
    baseline: e(2),
    mediators: [{ name: "visits", label: "high", own: e(1) }],
    channels: [{ name: "search", label: "low", spend: 7, contribution: e(5) }, { name: "posts", label: "medium", spend: 0, contribution: e(8) }],
  });
  assert.equal(report.periods[0].kpi, 0.3);
  assert.deepEqual([report.spans, report.reallocation, report.forecast, toReport({ ...input, periods: false }).periods], [[], null, null, []]);
  assert.deepEqual(report.explanations.map((x) => x.code), ["season_unchecked", "wide_interval", "small_effect"]);
  assert.ok(report.explanations.every((x) => x.says === FLAG_EXPLANATIONS[x.code]));
});

test("a report says which periods have a record of the KPI, and totals those", () => {
  const national = { ...table, geos: undefined, kpi: [1, NaN, 3], recorded: [true, false, true], gaps: [{ first: DAY + 31, last: DAY + 61 }] } as any;
  delete national.geos;
  const stored = JSON.parse(JSON.stringify(national));
  for (const gapped of [national, stored]) {
    const report = toReport({ ...input, table: gapped, model: modelOf(gapped) });
    assert.deepEqual(report.data.gaps, [{ start: "2026-01-01", end: "2026-01-31" }]);
    assert.equal(report.data.kpi, 4);
    assert.deepEqual(report.periods.map((p) => [p.recorded, p.kpi]), [[true, 1], [false, null], [true, 3]]);
    assert.deepEqual(JSON.parse(JSON.stringify(report)), report);
  }
});

test("a report holds the spans, the reallocation and the forecast it is given, a channel a part does not reach left out", () => {
  const spans = [{ span: { name: "2026", first: 1, periods: 2 }, kpi: 55, baseline: s(5), spend: [16, 0], mediators: [{ own: s(2), label: "high" }], channels: [{ contribution: s(11), roi: s(3) }, { contribution: s(17), roi: NONE }] }] as any;
  const moved = { spendBefore: 21, spendAfter: 20, boundary: 1.23456789, contributionBefore: s(1), contributionAfter: s(2), roiAfter: s(3) };
  const reallocation = { budget: 21, periods: [0, 2], uplift: s(1), totalBefore: s(2), totalAfter: s(3), channels: [{ name: "search", ...moved }, { name: "posts", ...moved, boundary: NaN, roiAfter: NONE }] } as any;
  const forecast = { expected: [s(1), s(2)], predicted: null, baseline: [s(3), s(4)], contributions: [[s(5), s(6)], [s(7), s(8)]], own: [[s(9), s(10)]], expectedTotal: s(3), predictedTotal: null, uplift: s(1), channelTotals: [s(11), s(15)] } as any;
  const report = toReport({ ...input, spans, reallocation, forecast });
  assert.deepEqual(report.spans, [{
    name: "2026", start: "2026-01-01", periods: 2, kpi: 55, baseline: e(5),
    mediators: [{ name: "visits", label: "high", own: e(2) }],
    channels: [{ name: "search", label: "low", spend: 16, contribution: e(11), roi: e(3) }, { name: "posts", label: "medium", spend: 0, contribution: e(17), roi: null }],
  }]);
  const after = { spendBefore: 21, spendAfter: 20, contributionBefore: e(1), contributionAfter: e(2) };
  const { periods: over, channels: [first] } = report.reallocation!;
  assert.deepEqual(over, [report.periods[0].start, report.periods[2].start]);
  assert.ok(Math.abs(first.boundary! - 1.23456789) < 1e-3);
  assert.equal(toReport({ ...input, reallocation: { ...reallocation, periods: null } }).reallocation!.periods, null);
  assert.deepEqual(report.reallocation, {
    budget: 21, periods: over, uplift: e(1), totalBefore: e(2), totalAfter: e(3),
    channels: [{ name: "search", label: "low", ...after, boundary: first.boundary, roiAfter: e(3) }, { name: "posts", label: "medium", ...after, boundary: null, roiAfter: null }],
  });
  assert.deepEqual([report.forecast!.expected, report.forecast!.predicted, report.forecast!.uplift], [e(3), null, e(1)]);
  assert.deepEqual(report.forecast!.channels[1], { name: "posts", label: "medium", contribution: e(15) });
  assert.deepEqual(report.forecast!.periods.map((p) => p.start), ["2026-03-01", "2026-04-01"]);
  assert.deepEqual(report.forecast!.periods[1], {
    start: "2026-04-01", expected: e(2), predicted: null, baseline: e(4),
    mediators: [{ name: "visits", label: "high", own: e(10) }],
    channels: [{ name: "search", label: "low", contribution: e(6) }, { name: "posts", label: "medium", contribution: e(8) }],
  });
  const predicted = toReport({ ...input, forecast: { ...forecast, predicted: [s(1), s(9)], predictedTotal: s(10) } }).forecast!;
  assert.deepEqual([predicted.predicted, predicted.periods[1].predicted], [e(10), e(9)]);
  const unreached = structuredClone(run) as any;
  unreached.results.channels[0].parts.mediators = [null];
  assert.deepEqual(toReport({ ...input, run: unreached }).channels[0].parts!.mediators, []);
});

test("a report of a grouped analysis has the labels the layers lowered, in every part, and the groups", () => {
  const medium = { roi: s(2), correlation: -0.8 };
  const layers: Layered = {
    all: { roi: s(9), label: "medium" },
    groups: [{ name: "demand", roi: s(4), label: "low", flags: ["collinear"], mediaRoi: s(3), tradesOff: true }],
    media: [
      { name: "search", group: 0, label: "low", ownLabel: "high", flags: ["trades_off"], partner: 1, ...medium },
      { name: "posts", group: -1, label: "medium", ownLabel: "medium", flags: [], partner: -1, ...medium },
    ],
  };
  const high = structuredClone(run) as any;
  Object.assign(high.results.channels[0], { reliability: { label: "high", flags: [] }, parts: null });
  const report = toReport({ ...input, run: high, layers });
  assert.deepEqual(report.channels.map((c) => [c.label, c.flags, c.group, c.tradesOffWith]), [["low", ["trades_off"], "demand", "posts"], ["medium", [], null, null]]);
  assert.deepEqual(report.periods[0].channels.map((c) => c.label), ["low", "medium"]);
  assert.deepEqual([report.total.roi, report.total.label], [e(9), "medium"]);
  assert.deepEqual(report.groups, [{ name: "demand", label: "low", flags: ["collinear"], channels: ["search"], spend: 21, roi: e(4), channelsRoi: e(3) }]);
  assert.deepEqual(report.explanations.map((x) => x.code), ["season_unchecked", "trades_off", "collinear"]);
  assert.throws(() => toReport({ ...input, layers: { ...layers, media: [...layers.media].reverse() } }), { name: "RangeError", message: /layers of different/ });
});

test("a report of what does not belong together is refused", () => {
  const { model } = input;
  const span = { span: { name: "", first: 1, periods: 2 }, channels: [{}, {}], mediators: [{}] };
  const cases: [Partial<ReportInput>, RegExp][] = [
    [{ table: { ...table, starts: table.starts.slice(1) } as any }, /different periods/],
    [{ table: { ...table, controls: [] } as any }, /different controls/],
    [{ model: { ...model, channels: [...model.channels].reverse() } as any }, /model and a run of different channels/],
    [{ model: { ...model, channels: model.channels.slice(1) } as any }, /model and a run of different channels/],
    [{ model: { ...model, mediators: [] } as any }, /different mediators/],
    [{ spans: [{ ...span, channels: [{}] }] as any }, /spans of different/],
    [{ spans: [{ ...span, mediators: [] }] as any }, /spans of different/],
    [{ spans: [{ ...span, span: { name: "", first: 2, periods: 2 } }] as any }, /spans of different/],
    [{ reallocation: { channels: [{ name: "posts" }, { name: "search" }] } as any }, /reallocation of different/],
    [{ reallocation: { periods: [table.starts.length], channels: [{ name: "search" }, { name: "posts" }] } as any }, /reallocation of different periods/],
    [{ forecast: { channelTotals: [s(1)], own: [[]] } as any }, /forecast of different/],
    [{ forecast: { channelTotals: [s(1), s(1)], own: [] } as any }, /forecast of different/],
  ];
  for (const [changed, message] of cases) assert.throws(() => toReport({ ...input, ...changed }), { name: "RangeError", message });
  assert.throws(() => toReport({ ...input, options: { seed: -1 } }), RangeError);
});

test("the period after one starts a day, a week or a month later, over a year's end too", () => {
  assert.deepEqual([startAfter(10, "day"), startAfter(10, "week"), startAfter(DAY, "month"), startAfter(DAY + 31, "month")], [11, 17, DAY + 31, DAY + 62]);
});
