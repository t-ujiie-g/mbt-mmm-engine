import assert from "node:assert/strict";
import { test } from "node:test";
import { groupModel, layered, mediaModel, nextMoveLabel, type Grouping } from "../src/layers.ts";
import type { ChannelResults, Level, Model, Results, RunLayers, Summary } from "../src/types.ts";
import { FormatError, model as readModel, results as readResults, toJson } from "../src/validate.ts";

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
    marginal_roi: s(roi / 2),
    response_curve: [s(1)],
    reliability: { label, flags: [], contraction: 0.5, interval_ratio: 2, rhat: 1, ess_bulk: 1000, active_periods: 3, variation: 0.5, max_correlation: 0.1, max_correlation_with: 0 },
  };
}

function run(channels: ChannelResults[], layers: RunLayers): Results {
  return {
    multipliers: [1],
    baseline: [s(1), s(1), s(1)],
    contributions: channels.map(() => [s(1), s(1), s(1)]),
    baseline_share: s(0.7),
    channels,
    run: { data_level: "high", points_per_effect: 20, divergent: 0, draws: 100, flags: [], kpi_like_controls: [] },
    layers,
  };
}

const MEDIA = run([channel("a1", "high", 3), channel("a2", "high", 1), channel("b1", "medium", 2), channel("pr", "low", NaN)], {
  groups: [s(2), s(2)],
  all: { roi: s(2), label: "medium" },
  channels: [
    { correlation: -0.8, partner: 1, trades_off: true },
    { correlation: -0.8, partner: 0, trades_off: true },
    { correlation: NaN, partner: -1, trades_off: false },
    { correlation: NaN, partner: -1, trades_off: false },
  ],
});
const GROUPS = run([channel("search", "medium", 2.1), channel("video", "high", 1.9), channel("pr", "low", NaN)], {
  groups: [],
  all: { roi: s(2), label: "medium" },
  channels: [0, 1, 2].map(() => ({ correlation: NaN, partner: -1, trades_off: false })),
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
  assert.deepEqual(got.all, GROUPS.layers!.all);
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

test("the layers refuse runs without their layers, or of another grouping", () => {
  const { layers: _, ...bare } = MEDIA;
  assert.throws(() => layered(bare, GROUPS, GROUPING), RangeError);
  assert.throws(() => layered(MEDIA, { ...GROUPS, channels: GROUPS.channels.slice(0, 2) }, GROUPING), RangeError);
  assert.throws(() => layered({ ...MEDIA, layers: { ...MEDIA.layers!, groups: MEDIA.layers!.groups.slice(1) } }, GROUPS, GROUPING), RangeError);
});

test("a run's layers are stored and read back; a stored run without them is read without them", () => {
  const back = readResults(JSON.parse(toJson(MEDIA)), 3, 4);
  assert.equal(back.layers!.channels[0].trades_off, true);
  assert.ok(Number.isNaN(back.layers!.channels[2].correlation));
  assert.equal(back.layers!.all.label, "medium");
  const { layers: _, ...bare } = MEDIA;
  assert.equal(readResults(JSON.parse(toJson(bare)), 3, 4).layers, undefined);
});

test("stored layers that are not what they should be are refused whole", () => {
  const stored = JSON.parse(toJson(MEDIA));
  const broken = [
    (l: any) => (l.groups = [...l.groups, ...l.groups, l.groups[0]]),
    (l: any) => (l.channels[0].partner = 4),
    (l: any) => (l.channels[0].partner = -2),
    (l: any) => (l.channels[0].trades_off = "yes"),
    (l: any) => (l.all.label = "certain"),
    (l: any) => l.channels.pop(),
  ];
  for (const breakIt of broken) {
    const copy = structuredClone(stored);
    breakIt(copy.layers);
    assert.throws(() => readResults(copy, 3, 4), FormatError, breakIt.toString());
  }
});

test("a stored model keeps each channel's group, below the number of channels", () => {
  const grouped = mediaModel(MODEL, GROUPING);
  assert.deepEqual(readModel(JSON.parse(toJson(grouped))).channels.map((c) => c.group), [0, 0, 1, undefined]);
  for (const group of [4, -1, 0.5]) {
    const copy = JSON.parse(toJson(grouped));
    copy.channels[0].group = group;
    assert.throws(() => readModel(copy), FormatError, String(group));
  }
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
