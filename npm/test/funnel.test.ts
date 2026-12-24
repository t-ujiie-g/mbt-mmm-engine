// The models of a full funnel made from the page's one model, against the inputs the reference makes
// of the same data (funnel.json), and the worker's answers for a run of them (funnel_results.json).
import assert from "node:assert/strict";
import { test } from "node:test";
import { WEEKS_PER_YEAR, buildEntry, camelKeys, fixtureConfig, readGolden } from "../../bench/lib/harness.mjs";
import { instantiate } from "../../engine_worker/js/host.mjs";
import { funnelModels } from "../src/funnel.ts";
import { averageSeries } from "../src/geo.ts";
import { groupModel, modelOf } from "../src/index.ts";
import { sliceModel } from "../src/model.ts";
import type { AnyModel, GeoModel, Model, PreparedTable } from "../src/types.ts";

const wasm = buildEntry(undefined, "_build/wasm-gc/release/build/engine_worker/engine_worker.wasm");
const engine = await instantiate(wasm);

// Whether every number of `a` is that of `b` within 1e-9 of its size, whatever holds them.
function same(a: any, b: any, at = ""): void {
  if (typeof b === "number") return assert.ok(Math.abs(a - b) <= 1e-9 * Math.max(1, Math.abs(b)), `${at}: ${a} for ${b}`);
  if (b === null || typeof b !== "object") return assert.equal(a, b, at);
  assert.deepEqual(Object.keys(a), Object.keys(b), at);
  for (const key of Object.keys(b)) same(a[key], b[key], `${at}.${key}`);
}

const GOLDEN = readGolden("funnel.json");
const MOVED_BY = [[0, 1], [0, 2]];

// A dataset of funnel.json as the page's model: its outcome model with the mediators apart.
function pageModel(dataset: string): AnyModel {
  const { inputs } = GOLDEN[dataset][0];
  const geo = inputs.geos.length > 1;
  const C = 4;
  const channels = inputs.channels.slice(0, C).map((name: string, i: number) => ({
    name,
    variable: inputs.specs[i].variable ?? "media",
    effect: "roi",
    spend: inputs.spend[i],
    media: inputs.media[i],
    frequency: inputs.frequency[i],
    flags: [...(i === 0 ? ["reported_kpi", "no_search_volume"] : []), ...(geo && i === 0 ? ["national_only"] : [])],
  }));
  return {
    kpi: geo ? inputs.kpi : inputs.kpi[0],
    ...(geo ? { population: inputs.population, controlsMean: [true, false] } : {}),
    controls: inputs.controls,
    channels,
    mediators: MOVED_BY.map((movedBy, j) => ({ name: inputs.channels[C + j], series: inputs.media[C + j], movedBy })),
    periodsPerYear: WEEKS_PER_YEAR,
    config: fixtureConfig(inputs.kpi[0].length, WEEKS_PER_YEAR),
  } as AnyModel;
}

test("the models of a full funnel are those of the reference, national and of geos", () => {
  for (const [dataset, goldens] of Object.entries<any[]>(GOLDEN)) {
    const page = pageModel(dataset);
    const { outcome, mediators } = funnelModels(engine, page);
    [outcome, ...mediators.map((m) => m.model)].forEach((model: any, k) => {
      const want = goldens[k].inputs;
      const rows = (series: any) => (want.geos.length > 1 ? series : [series]);
      same(rows(model.kpi), want.kpi, "kpi");
      same(model.population ?? [1], want.population, "population");
      same(model.controls, want.controls, "controls");
      model.channels.forEach((c: any, i: number) => {
        const { variable = "media", effect = "roi", ...priors } = camelKeys(want.specs[i]);
        assert.deepEqual([c.variable, c.effect], [variable, effect]);
        same([c.spend, c.media, c.frequency ?? null], [want.spend[i], want.media[i], want.frequency[i]], want.channels[i]);
        for (const key of Object.keys(priors)) same(c.priors[key], priors[key], key);
      });
    });
    assert.deepEqual(mediators.map((m) => m.movedBy), MOVED_BY);
    // What is said of the KPI, and of a national channel in a national model, is not said of the mediator.
    const geo = "population" in page;
    assert.deepEqual(mediators[0].model.channels[0].flags, ["no_search_volume", ...(geo ? ["national_only"] : [])]);
    assert.deepEqual(mediators[1].model.channels[0].flags, ["no_search_volume"]);
  }
});

test("a model without mediators is its own and only model; a mediator moved by no channel has none", () => {
  const { mediators, ...page } = pageModel("funnel_weekly");
  assert.deepEqual(funnelModels(engine, page as Model), { outcome: page, mediators: [] });
  const [alone] = funnelModels(engine, { ...page, mediators: [{ ...mediators![0], movedBy: [] }] } as Model).mediators;
  assert.deepEqual([alone.model.channels, alone.movedBy], [[], []]);
});

test("a channel without spend has a share of the mediator, and history follows its channel to the country", () => {
  const page = pageModel("funnel_geo") as GeoModel;
  const [tv, video, social] = page.channels;
  const free = { ...social, spend: (social.spend as number[][]).map((row) => row.map(() => 0)), effect: "share" as const, mediaHistory: page.population.map((_, g) => [g, 1]) };
  const seen = { ...video, mediaHistory: [[10], [30], [0], [0], [0]], frequencyHistory: [[1], [3], [0], [0], [0]] };
  const model = { ...page, channels: [tv, seen, free], mediators: [{ ...page.mediators![1], movedBy: [2, 1], history: [7] }] };
  const { outcome, mediators } = funnelModels(engine, model);
  assert.deepEqual(outcome.channels[3].mediaHistory, [7]);
  const [ofFree, ofSeen] = mediators[0].model.channels;
  assert.deepEqual([ofFree.effect, ofFree.mediaHistory, ofFree.priors!.shareB], ["share", [10, 5], 99]);
  assert.deepEqual([ofSeen.effect, ofSeen.mediaHistory, ofSeen.frequencyHistory], ["roi", [40], [2.5]]);
  assert.deepEqual(averageSeries([[1, 2], [5, 6]], [3, 1]), [2, 3]);
  assert.deepEqual(averageSeries([1, 2], [3, 1]), [1, 2]);
});

test("a mediator moved by what is no channel of the model, or by one twice, is refused", () => {
  const page = pageModel("funnel_weekly") as Model;
  const refused = (changed: object) => assert.throws(() => funnelModels(engine, { ...page, mediators: [{ ...page.mediators![0], ...changed }] }), RangeError);
  for (const movedBy of [[4], [-1], [0.5], [0, 0]]) refused({ movedBy });
  refused({ movers: [page.channels[0]] });
});

test("the mediators of a table reach its model by the places of their channels, and are cut with it", () => {
  const channel = (name: string) => ({ name, variable: "media", effect: "roi", spend: [1, 2, 3], media: [1, 2, 3], mediaHistory: [], frequency: null, frequencyHistory: null, flags: [] });
  const table = { period: "week", periodsPerYear: 52, starts: [0, 7, 14], kpi: [1, 2, 4], channels: ["a", "b", "__proto__"].map(channel), controls: [], mediators: [{ name: "searches", values: [5, 6, 8], history: [4], movedBy: ["b", "__proto__"] }] };
  const model = modelOf(table as unknown as PreparedTable);
  assert.deepEqual(model.mediators, [{ name: "searches", series: [5, 6, 8], history: [4], movedBy: [1, 2] }]);
  const cut = (from: number, to?: number) => sliceModel({ ...model, mediators: [{ ...model.mediators![0], movers: model.channels.slice(1) }] }, from, to).mediators![0];
  assert.deepEqual([cut(0, 2).series, cut(0, 2).history, cut(0, 2).movers!.map((c) => c.media)], [[5, 6], [4], [[1, 2], [1, 2]]]);
  assert.deepEqual([cut(1).series, cut(1).history], [[6, 8], undefined]);
  assert.ok(!("mediators" in modelOf({ ...table, mediators: [] } as unknown as PreparedTable)));
});

// The worker in this process, as worker.test.ts runs it.
let answer: (message: any) => void = () => {};
const worker: any = { postMessage: (message: any) => message.type === "result" && answer(message) };
Object.assign(globalThis, { self: worker });
await import("../src/worker.ts");
worker.onmessage({ data: { type: "init", module: new WebAssembly.Module(wasm) } });
const call = (op: string, args: object): Promise<any> =>
  new Promise((resolve) => {
    answer = resolve;
    worker.onmessage({ data: { type: "call", id: 1, op, ...args } });
  });

test("the worker answers for the whole of a full funnel: the results of funnel_results.json and each mediator's own", async () => {
  for (const g of readGolden("funnel_results.json").filter((g: any) => g.weeks_before === 0)) {
    const model = pageModel(g.dataset);
    const [chains, ...mediators] = g.draws.map((draws: number[][]) => [{ draws: Float64Array.from(draws.flat()), divergent: 0 }]);
    const run = { model, chains, mediators };
    const { value } = await call("summarise", { ...run, multipliers: g.multipliers });
    const { results } = value;
    results.channels.forEach((c: any, i: number) => {
      assert.equal(c.name, model.channels[i].name);
      same(c.contribution.q50, g.results.contribution.q50[i]);
      same(c.parts.direct.roi.q95, g.results.roi_parts.q95[i][0]);
    });
    assert.deepEqual(results.mediators.map((m: any) => m.name), ["searches", "visits"]);
    results.mediators.forEach((m: any, j: number) => same(m.ownTotal.mean, g.results.own_total.mean[j]));
    assert.equal(results.layers.channels.length, 4);
    // Of its own: what the channels bring to the mediator, in its units.
    assert.deepEqual(value.mediators.map((r: any) => r.channels.map((c: any) => c.name)), [["tv", "video"], ["tv", "social"]]);
    const atPoint = GOLDEN[g.dataset].map((m: any) => [{ draws: Float64Array.from(m.points[0].theta), divergent: 0 }]);
    const { value: point } = await call("summarise", { model, chains: atPoint[0], mediators: atPoint.slice(1), multipliers: [1] });
    point.mediators.forEach((r: any, j: number) => r.contributions.forEach((series: any[], i: number) => same(series.map((s) => s.mean), GOLDEN[g.dataset][1 + j].contributions[i])));
    const other = await call("summarise", { ...run, mediators: mediators.slice(1), multipliers: [1] });
    assert.equal(other.error.name, "TypeError");
    assert.match(other.error.message, /not of this model/);

    const { value: quick } = await call("quickResults", { model });
    const { value: mode } = await call("quick", { model });
    assert.deepEqual(quick.mode, mode);
    assert.equal(quick.channels.length, 4);
    const { value: part } = await call("chain", { model, part: 2, settings: { seed: 1, chain: 5, warmup: 2, draws: 1, targetAccept: 0.9 } });
    assert.equal(part.draws.length, g.draws[2][0].length);
  }
});

test("a holdout has every model, or none when one of them cannot be made", async () => {
  const model = pageModel("funnel_weekly") as Model;
  const { value } = await call("holdout", { model });
  assert.equal(value.model.mediators.length, 2);
  assert.equal(value.model.mediators[0].series.length, model.kpi.length - value.length);
  // Constant but for the periods held out.
  const flat = Array.from(model.kpi, (_, t) => (t < model.kpi.length - value.length ? 3 : 4));
  const mediators = [{ ...model.mediators![0], series: flat }];
  assert.deepEqual((await call("holdout", { model: { ...model, mediators } })).value, null);
});

// The chains of every model of `model`, short: what they say is not looked at here.
async function sampled(model: AnyModel) {
  const chains = [];
  for (let part = 0; part <= model.mediators!.length; part++) {
    const { value, error } = await call("chain", { model, part, settings: { seed: 1, chain: part, warmup: 10, draws: 5, targetAccept: 0.9 } });
    assert.equal(error, undefined);
    chains.push([{ draws: value.draws, divergent: 0 }]);
  }
  return { model, chains: chains[0], mediators: chains.slice(1) };
}

test("a mediator no channel moves, a channel without spend and the groups go through a run and its holdout", async () => {
  for (const dataset of ["funnel_weekly", "funnel_geo"]) {
    const page = pageModel(dataset) as GeoModel;
    const [searches, visits] = page.mediators!;
    const channels = page.channels.map((c, i) => (i === 2 ? { ...c, effect: "share" as const, spend: (c.media as any).map((x: any) => (Array.isArray(x) ? x.map(() => 0) : 0)) } : c));
    // The channels each mediator's part of a channel is there for.
    const cases: [GeoModel, number[][]][] = [
      [{ ...page, mediators: [{ ...searches, movedBy: [] }, visits] }, [[], [0, 2]]],
      [{ ...page, channels }, MOVED_BY],
      [groupModel(page, { groupOf: [0, 1, 0, -1], names: ["online", "video"] }), [[0, 1], [0]]],
    ];
    for (const [model, movedBy] of cases) {
      const run = await sampled(model);
      const { results, mediators } = (await call("summarise", { ...run, multipliers: [1] })).value;
      const through = movedBy.map((_, j) => results.channels.flatMap((c: any, i: number) => (c.parts.mediators[j] === null ? [] : [i])));
      assert.deepEqual(through, movedBy);
      assert.deepEqual(mediators.map((r: any) => r.channels.length), movedBy.map((by) => by.length));
      const { value: holdout } = await call("holdout", { model });
      const { value } = await call("holdoutFit", { ...(await sampled(holdout.model)), model, holdout });
      assert.equal(value.fitted.length, holdout.length);
      assert.ok(value.fitted.every(Number.isFinite));
    }
  }
});
