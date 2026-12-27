// The part of chromium.mjs on a full funnel: funnel_weekly from a file to its results through the
// package, against the engine's exports in Node given the dataset, bit for bit.
import assert from "node:assert/strict";
import * as engine from "../../engine_worker/js/engine.mjs";
import { WEEKS_PER_YEAR, readGolden } from "../lib/harness.mjs";

const SETTINGS = { seed: 20261224, chains: 2, warmup: 20, draws: 10, targetAccept: 0.9, multipliers: [0, 1, 2] };
const CHANNELS = ["tv", "video", "social", "brand_search"];
// The visits' list is left to the default: every channel but brand search.
const MOVED_BY = [[0, 1], [0, 1, 2]];
const { inputs } = readGolden("funnel.json").funnel_weekly[0];
const [kpi, T] = [inputs.kpi[0], inputs.kpi[0].length];

// The dataset as a file, with its mediators.
export function csv() {
  const date = (t) => new Date(Date.UTC(2023, 0, 2 + 7 * t)).toISOString().slice(0, 10);
  const columns = {
    date: Array.from({ length: T }, (_, t) => date(t)),
    kpi,
    demand: inputs.controls[0],
    promo: inputs.controls[1],
    ...Object.fromEntries(CHANNELS.map((name, i) => [name, inputs.spend[i]])),
    video_reach: inputs.media[1],
    video_frequency: inputs.frequency[1],
    searches: inputs.media[4],
    visits: inputs.media[5],
  };
  const row = (t) => Object.values(columns).map((c) => c[t]).join(",");
  return [Object.keys(columns).join(","), ...Array.from({ length: T }, (_, t) => row(t))].join("\n") + "\n";
}

// The outcome model and each mediator's, given to the exports series by series.
function models(e, n = T, config = undefined) {
  const head = (series) => series.slice(0, n);
  const sum = (series) => series.reduce((a, b) => a + b, 0);
  const common = { controls: inputs.controls.map(head), periodsPerYear: WEEKS_PER_YEAR, config };
  const channel = (i) => ({ variable: i === 1 ? "reach_frequency" : i > 3 ? "linear" : "media", effect: i > 3 ? "share" : "roi", spend: head(inputs.spend[i]), media: head(inputs.media[i]), frequency: i === 1 ? head(inputs.frequency[1]) : null, flags: i === 3 ? ["demand_harvesting"] : [] });
  const mediators = MOVED_BY.map((movedBy, j) => {
    const series = head(inputs.media[4 + j]);
    const paid = engine.paidTotalPrior(e, sum(series), movedBy.map((i) => sum(head(inputs.spend[i]))));
    return { movedBy, model: { ...common, kpi: series, channels: movedBy.map(channel).map((c) => ({ ...c, priors: { ...engine.defaultPriors(e, c.variable), ...paid } })) } };
  });
  return { outcome: { ...common, kpi: head(kpi), channels: [0, 1, 2, 3, 4, 5].map(channel) }, mediators };
}

function sampled(e, model, part) {
  return Array.from({ length: SETTINGS.chains }, (_, k) => {
    engine.build(e, model);
    return engine.chain(e, { ...SETTINGS, chain: part * SETTINGS.chains + k });
  });
}

const runsOf = (e, { outcome, mediators }) => ({ chains: sampled(e, outcome, 0), mediators: mediators.map((m, j) => ({ ...m, chains: sampled(e, m.model, 1 + j) })) });

function inNode(e) {
  const C = CHANNELS.length;
  const all = models(e);
  const run = runsOf(e, all);
  const named = (channels, names) => channels.map((c, i) => ({ name: names[i], ...c }));
  const summary = (chains, names, J = 0) => {
    const results = engine.summarise(e, chains, SETTINGS.multipliers, T, names.length, J);
    return { ...results, channels: named(results.channels, names), layers: engine.layers(e, names.map(() => -1), names.length) };
  };
  const mediators = run.mediators.map((m, j) => {
    engine.build(e, m.model);
    return { name: inputs.channels[4 + j], results: summary(m.chains, m.movedBy.map((i) => CHANNELS[i])) };
  });
  engine.poolRun(e, all.outcome, [], run.mediators);
  const results = summary(run.chains, CHANNELS, 2);
  results.mediators = named(results.mediators, inputs.channels.slice(4));
  const last = (series) => series.slice(-4);
  const plan = { horizon: 4, controls: [null, [0, 0, 0, 1]], media: inputs.media.slice(0, C).map(last), frequency: [null, last(inputs.frequency[1]), null, null] };
  const { channels, ...reallocation } = engine.reallocate(e, C);
  const found = {
    chains: [run, ...run.mediators].map((r) => r.chains.map((c) => ({ draws: Array.from(c.draws), divergent: c.divergent, step: c.step }))),
    results,
    mediators,
    reallocation: { ...reallocation, channels: named(channels, CHANNELS) },
    forecast: engine.forecast(e, 2, C, { ...plan, noiseSeed: 7 }, 2),
    nextMoves: [engine.nextMove(e, 2, C, { ...plan, seed: 11 }, 2)],
    fit: Array.from(engine.fit(e, T).fitted),
  };
  const length = engine.holdoutLength(e, new Array(T).fill(true));
  const early = models(e, T - length, engine.defaultConfig(e, T, WEEKS_PER_YEAR));
  const earlyRun = runsOf(e, early);
  engine.poolRun(e, early.outcome, earlyRun.chains, earlyRun.mediators);
  const tail = (model, n) => ({
    kpi: model.kpi.slice(-length),
    controls: model.controls.map((c) => c.slice(-length)),
    channels: model.channels.slice(0, n).map((c) => ({ media: c.media.slice(-length), frequency: c.frequency?.slice(-length) })),
  });
  const actual = [tail(all.outcome, C), ...all.mediators.map((m) => tail(m.model, m.movedBy.length))];
  found.holdout = { length, fitted: Array.from(engine.heldOut(e, actual[0], actual.slice(1))) };
  return found;
}

/** Runs the page's `runFunnel` and checks what it gives; `e` is the engine of the same wasm in Node. */
export async function checkFunnel(page, e) {
  const got = await page.evaluate(([bytes, settings]) => window.runFunnel(bytes, settings), [Array.from(new TextEncoder().encode(csv())), SETTINGS]);
  assert.deepEqual(got.table.mediators, [4, 5].map((i, j) => ({ name: inputs.channels[i], values: inputs.media[i], history: [], movedBy: MOVED_BY[j].map((c) => CHANNELS[c]) })));
  const want = inNode(e);
  for (const key of Object.keys(want)) assert.deepEqual(got[key], want[key], key);
  assert.deepEqual(got.stored, got.forecast);
  assert.match(got.withoutMediators, /not of this model/);
  assert.deepEqual(got.quick.channels.map((c) => c.name), CHANNELS);

  // Each chain counts the transitions of the three models, one after the other.
  const total = 3 * (SETTINGS.warmup + SETTINGS.draws);
  assert.deepEqual(got.progress.at(-1), { done: new Array(SETTINGS.chains).fill(total), total });
  got.progress.forEach((p, i) => i > 0 && p.done.forEach((n, c) => assert.ok(n >= got.progress[i - 1].done[c])));

  // A span carries the labels of the run, for the total, each part and each mediator.
  const [span] = got.spans;
  assert.deepEqual(span.mediators.map((m) => m.label), got.results.mediators.map((m) => m.reliability.label));
  span.channels.forEach((c, i) => {
    const { reliability, parts } = got.results.channels[i];
    assert.equal(c.label, reliability.label);
    assert.deepEqual([c.parts.direct.label, ...c.parts.mediators.map((p) => p?.label)], [parts.direct.label, ...parts.mediators.map((p) => p?.label)]);
    assert.deepEqual(parts.mediators.map((p) => p !== null), MOVED_BY.map((by) => by.includes(i)));
  });
  assert.ok(got.trial.total.mean > 0);
  // The searches are moved by tv and video, the visits by social too: both groups move both.
  assert.deepEqual(got.movedBy, [[0, 1], [0, 1]]);
  assert.deepEqual([got.layers.groups.length, got.layers.media.length], [2, 4]);
}
