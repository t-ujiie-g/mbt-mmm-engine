// The page of chromium_funnel.mjs: a file with two mediators from its bytes to the results of the
// full funnel through the API of mbt-mmm, as an application calls it.
import { Engine, groupModel, layered, mediaModel, modelOf } from "/dist/index.js";

const ROLES = { kpi: "kpi", demand: "control", promo: "control", tv: "spend", video: "spend", video_reach: "reach", video_frequency: "frequency", social: "spend", brand_search: "spend", searches: "mediator", visits: "mediator" };
const channel = (name) => ({ name, spend: [name], media: [], reach: null, frequency: null, kind: name, outcome: false });

window.runFunnel = async (bytes, settings) => {
  const engine = await Engine.start();
  const file = await engine.readCsv(Uint8Array.from(bytes));
  const { days, granularity } = await engine.readDates(0);
  const sources = [];
  for (const [name, role] of Object.entries(ROLES)) sources.push({ name, role, granularity, days, values: (await engine.readNumbers(file.header.indexOf(name))).values });
  const table = await engine.prepare({
    sources,
    channels: ["tv", "video", "social", "brand_search"].map((name) => ({ ...channel(name), ...(name === "video" ? { reach: "video_reach", frequency: "video_frequency" } : {}) })),
    controls: ["demand", "promo"].map((source) => ({ source, mean: false, search_volume: false })),
    mediators: [
      { source: "searches", moved_by: ["tv", "video"] },
      { source: "visits", moved_by: null },
    ],
    intervals: [],
    kpi_outcome: false,
  });
  const model = modelOf(table);
  const quick = await engine.quickResults(model);
  const sampling = engine.sample(model, settings);
  const progress = [];
  for await (const p of sampling) progress.push(p);
  const run = await sampling.result;
  const last = (series, n) => (series === null ? null : Array.from(series).slice(-n));
  const plan = { horizon: 4, controls: [null, [0, 0, 0, 1]], media: model.channels.map((c) => last(c.media, 4)), frequency: model.channels.map((c) => last(c.frequency, 4)) };
  const holdout = await engine.holdout(model);
  const holdoutRun = await engine.sample(holdout.model, settings).result;
  // The layers: tv and social as one group, video as another; brand search stands alone.
  const grouping = { groupOf: [0, 1, 0, -1], names: ["reach", "online"] };
  const media = await engine.sample(mediaModel(model, grouping), settings).result;
  const byGroup = groupModel(model, grouping);
  const groups = await engine.sample(byGroup, settings).result;
  const draws = (chains) => chains.map((c) => ({ draws: Array.from(c.draws), divergent: c.divergent, step: c.step }));
  const out = {
    table,
    quick: { ...quick, mode: Array.from(quick.mode) },
    progress,
    chains: [run, ...run.mediators].map((r) => draws(r.chains)),
    results: run.results,
    mediators: run.mediators.map((m) => ({ name: m.name, results: m.results })),
    spans: await engine.spans(model, run, [{ name: "a year", first: 0, periods: 52 }]),
    trial: await engine.periodTrial(model, run, [8, 9, 10], [2, 1, 1, 1]),
    reallocation: await engine.reallocate(model, run),
    forecast: await engine.forecast(model, run, { ...plan, noiseSeed: 7 }),
    // A run as an application reads it back from its storage: the draws alone.
    stored: await engine.forecast(model, { chains: run.chains, mediators: run.mediators.map(({ chains }) => ({ chains })) }, { ...plan, noiseSeed: 7 }),
    nextMoves: await engine.nextMoves(model, run, [{ ...plan, seed: 11 }]),
    fit: Array.from((await engine.fit(model, run)).fitted),
    holdout: { length: holdout.length, fitted: Array.from((await engine.holdoutFit(model, holdout, holdoutRun)).fitted) },
    layers: layered(media.results, groups.results, grouping),
    movedBy: byGroup.mediators.map((m) => m.movedBy),
    withoutMediators: await engine.forecast(model, { chains: run.chains }, plan).then(() => null, (e) => e.message),
  };
  engine.close();
  return out;
};
