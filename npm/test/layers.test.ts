import assert from "node:assert/strict";
import { test } from "node:test";
import { groupModel, layered, mediaModel, nextMoveLabel, type Grouping } from "../src/layers.ts";
import type { ChannelResults, Level, Model, ModelMediator, Results, RunLayers, Summary } from "../src/types.ts";

const s = (q50: number): Summary => ({ mean: q50, q05: q50 / 2, q50, q95: q50 * 2 });

const MODEL: Model = {
  kpi: [100, 120, 110],
  controls: [],
  channels: [
    { name: "a1", variable: "media", effect: "roi", spend: [1, 2, 3], media: [1, 2, 3], frequency: null, flags: ["no_search_volume"] },
    { name: "a2", variable: "media", effect: "roi", spend: [4, 5, 6], media: [9, 9, 9], frequency: null },
    { name: "b1", variable: "media", effect: "roi", spend: [7, 8, 9], media: [7, 8, 9], frequency: null, flags: ["demand_harvesting"] },
    { name: "pr", variable: "reach_frequency", effect: "share", spend: [0, 0, 0], media: [5, 5, 5], frequency: [2, 2, 2] },
  ],
  periodsPerYear: 52,
};
const GROUPING: Grouping = { groupOf: [0, 0, 1, -1], names: ["search", "video"] };

function channel(name: string, label: Level, roi: number): ChannelResults {
  return {
    name,
    contribution: s(1),
    roi: s(roi),
    share: s(0.1),
    marginalRoi: s(roi / 2),
    responseCurve: [s(1)],
    reliability: { label, flags: [], contraction: 0.5, intervalRatio: 2, rhat: 1, essBulk: 1000, activePeriods: 3, variation: 0.5, maxCorrelation: 0.1, maxCorrelationWith: 0, pointsPerEffect: 20 },
    parts: null,
  };
}

function run(channels: ChannelResults[], layers: RunLayers): Results {
  return {
    multipliers: [1],
    baseline: [s(1), s(1), s(1)],
    contributions: channels.map(() => [s(1), s(1), s(1)]),
    baselineShare: s(0.7),
    channels,
    run: { dataLevel: "high", pointsPerEffect: 20, divergent: 0, draws: 100, flags: [], kpiLikeControls: [], mediaHistory: 0 },
    mediators: [],
    layers,
  };
}

const MEDIA = run([channel("a1", "high", 3), channel("a2", "high", 1), channel("b1", "medium", 2), channel("pr", "low", NaN)], {
  groups: [s(2), s(2)],
  all: { roi: s(2), label: "medium" },
  channels: [
    { correlation: -0.8, partner: 1, tradesOff: true },
    { correlation: -0.8, partner: 0, tradesOff: true },
    { correlation: NaN, partner: -1, tradesOff: false },
    { correlation: NaN, partner: -1, tradesOff: false },
  ],
});
const GROUPS = run([channel("search", "medium", 2.1), channel("video", "high", 1.9), channel("pr", "low", NaN)], {
  groups: [],
  all: { roi: s(2), label: "medium" },
  channels: [0, 1, 2].map(() => ({ correlation: NaN, partner: -1, tradesOff: false })),
});

test("the model of the media gives each channel its group, and none to a channel in no group", () => {
  const m = mediaModel({ ...MODEL, channels: MODEL.channels.map((c) => ({ ...c, group: 7 })) }, GROUPING);
  assert.deepEqual(m.channels.map((c) => c.group), [0, 0, 1, undefined]);
  assert.ok(!("group" in m.channels[3]));
});

test("the model of the groups sums each group's spend, keeps its media's input flags and the channels in no group", () => {
  const m = groupModel(MODEL, GROUPING);
  assert.deepEqual(m.channels.map((c) => c.name), ["search", "video", "pr"]);
  assert.deepEqual(m.channels[0].spend, [5, 7, 9]);
  assert.deepEqual(m.channels[0].media, [5, 7, 9]);
  assert.deepEqual(m.channels[1].spend, [7, 8, 9]);
  assert.deepEqual(m.channels[0].flags, ["no_search_volume"]);
  assert.deepEqual(m.channels[1].flags, ["demand_harvesting"]);
  assert.equal(m.channels[0].variable, "media");
  assert.equal(m.channels[0].effect, "roi");
  assert.equal(m.channels[0].frequency, null);
  assert.deepEqual(m.channels[2], MODEL.channels[3]);
  assert.equal(m.kpi, MODEL.kpi);
});

test("the media before the KPI of a group is that of its media whose variable is their spend", () => {
  const histories = [[1, 2, 3], [50, 50, 50], [4], [6, 6, 6]];
  const channels = MODEL.channels.map((c, i) => ({ ...c, mediaHistory: histories[i] }));
  const m = groupModel({ ...MODEL, channels }, { groupOf: [0, 0, 0, -1], names: ["all"] });
  // a2 is not its spend and adds nothing; b1 has one week, after two of zeros.
  assert.deepEqual(m.channels.map((c) => c.mediaHistory), [[1, 2, 7], [6, 6, 6]]);
  assert.deepEqual(groupModel(MODEL, GROUPING).channels[0].mediaHistory, []);
});

test("the model of the groups has a record of the KPI where the media's has", () => {
  const recorded = Array.from(MODEL.kpi, (_, t) => t > 0);
  assert.deepEqual(groupModel({ ...MODEL, recorded }, GROUPING).recorded, recorded);
});

test("a mediator of the model of the groups is moved by the groups that have spend on media that move it", () => {
  const mediator: ModelMediator = { name: "searches", series: [5, 6, 7], history: [4], movedBy: [3, 1, 0] };
  const { mediators, channels } = groupModel({ ...MODEL, mediators: [mediator, { ...mediator, name: "visits", movedBy: [1, 2] }] }, GROUPING);
  const [searches, visits] = mediators!;
  assert.deepEqual([searches.name, searches.series, searches.history, searches.movedBy], ["searches", [5, 6, 7], [4], [0, 2]]);
  assert.deepEqual(searches.movers, [channels[0], channels[2]]);
  // Of the search media only a2 moves the visits.
  assert.deepEqual([visits.movedBy, visits.movers!.map((c) => [c.name, c.media])], [[0, 1], [["search", [4, 5, 6]], ["video", [7, 8, 9]]]]);
  // Media without spend add nothing to a group, whose variable is its spend.
  const all = { groupOf: [0, 0, 0, 0], names: ["all"] };
  const none = groupModel({ ...MODEL, mediators: [{ ...mediator, movedBy: [3] }] }, all).mediators![0];
  assert.deepEqual([none.movedBy, none.movers], [[], []]);
  assert.ok(!("mediators" in groupModel(MODEL, GROUPING)));
});

test("a grouping that does not fit the model is refused", () => {
  for (const g of [
    { groupOf: [0, 0, 1], names: ["a", "b"] },
    { groupOf: [0, 0, 2, -1], names: ["a", "b"] },
    { groupOf: [0, 0, 0, -2], names: ["a"] },
    { groupOf: [0, 0.5, 0, -1], names: ["a"] },
    { groupOf: [0, 0, 0, -1], names: ["a", "unused"] },
  ]) {
    assert.throws(() => groupModel(MODEL, g), RangeError, JSON.stringify(g));
    assert.throws(() => mediaModel(MODEL, g), RangeError, JSON.stringify(g));
  }
});

test("the layers: all advertising from the groups, each medium held to its group's label, trade-offs with their group's pooled roi", () => {
  const got = layered(MEDIA, GROUPS, GROUPING);
  assert.deepEqual(got.all, GROUPS.layers.all);
  assert.deepEqual(got.groups.map((g) => [g.name, g.label, g.roi.q50, g.mediaRoi.q50, g.tradesOff]), [
    ["search", "medium", 2.1, 2, true],
    ["video", "high", 1.9, 2, false],
  ]);
  assert.deepEqual(got.media.map((m) => [m.name, m.ownLabel, m.label, m.partner]), [
    ["a1", "high", "medium", 1],
    ["a2", "high", "medium", 0],
    ["b1", "medium", "medium", -1],
    ["pr", "low", "low", -1],
  ]);
  assert.deepEqual(got.media[0].flags, ["trades_off"]);
  assert.deepEqual(got.media[2].flags, []);
  // The run's own results are not changed.
  assert.deepEqual(MEDIA.channels[0].reliability.flags, []);
});

test("the layers refuse runs of another grouping", () => {
  const [search, video, pr] = GROUPS.channels;
  for (const channels of [[video, search, pr], [search, video, { ...pr, name: "radio" }]]) assert.throws(() => layered(MEDIA, { ...GROUPS, channels }, GROUPING), RangeError);
  assert.throws(() => layered(MEDIA, { ...GROUPS, channels: GROUPS.channels.slice(0, 2) }, GROUPING), RangeError);
  assert.throws(() => layered({ ...MEDIA, layers: { ...MEDIA.layers, groups: MEDIA.layers.groups.slice(1) } }, GROUPS, GROUPING), RangeError);
});

test("a next move takes the lower of the channel's label and the highest its flags allow", () => {
  const cases: [Level, Level, Level][] = [
    ["high", "high", "high"],
    ["high", "medium", "medium"],
    ["medium", "high", "medium"],
    ["low", "medium", "low"],
    ["high", "low", "low"],
  ];
  for (const [label, cap, want] of cases) assert.equal(nextMoveLabel(label, { cap }), want);
});
