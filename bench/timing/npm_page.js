// The page of npm.mjs: weekly_10ch.csv, and the files of geo_skewed, through the API of mbt-mmm as an
// application calls it, timed.
import { Engine, isGeoModel, modelOf } from "/dist/index.js";
import { channelOf, nationalTable, populationOf, sourcesOf } from "/lib/page.js";

const round = (ms) => Math.round(ms * 10) / 10;
async function timed(f) {
  const start = performance.now();
  const value = await f();
  return [value, round(performance.now() - start)];
}

// geo_skewed: 10 geos, two channels of spend per geo, a national one and one by reach and frequency.
async function geoTable(engine, files) {
  const sources = [
    ...(await sourcesOf(engine, files.local, { kpi: "kpi", search: "spend", social: "spend", video_spend: "spend", video_reach: "reach", video_frequency: "frequency", temperature: "control" })),
    ...(await sourcesOf(engine, files.national, { tv: "spend", holiday: "control" })),
  ];
  const { table } = await engine.prepareGeo({
    sources,
    channels: [...["search", "social", "tv"].map(channelOf), { ...channelOf("video"), spend: ["video_spend"], reach: "video_reach", frequency: "video_frequency" }],
    controls: [
      { source: "temperature", mean: true, searchVolume: false },
      { source: "holiday", mean: false, searchVolume: false },
    ],
    intervals: [],
    kpiOutcome: false,
    population: await populationOf(engine, files.population),
  });
  return table;
}

// From the bytes of the files to a run and the plans on it: each step's wall time.
async function measure(tableOf, settings) {
  const ms = {};
  let engine;
  [engine, ms.engine_start] = await timed(() => Engine.start());
  const [table, prepare] = await timed(() => tableOf(engine));
  ms.read_and_prepare = prepare;
  const model = modelOf(table);
  [, ms.quick_results] = await timed(() => engine.quickResults(model));
  // The run: a worker per chain, the summary after the last.
  let firstProgress = null;
  const start = performance.now();
  const sampling = engine.sample(model, settings);
  for await (const p of sampling) if (firstProgress === null && p) firstProgress = round(performance.now() - start);
  const run = await sampling.result;
  ms.run = round(performance.now() - start);
  ms.first_progress = firstProgress;
  [, ms.reallocation] = await timed(() => engine.reallocate(model, run));
  [, ms.fit] = await timed(() => engine.fit(model, run));
  engine.close();
  const rhat = Math.max(...run.results.channels.map((c) => c.reliability.rhat));
  const ess = Math.min(...run.results.channels.map((c) => c.reliability.essBulk));
  return { ms, geos: isGeoModel(model) ? table.geos.length : null, divergent: run.results.run.divergent, draws: run.results.run.draws, rhat_max: rhat, ess_bulk_min: ess, labels: run.results.channels.map((c) => c.reliability.label) };
}

window.run = (bytes, settings) => measure(async (engine) => (await nationalTable(engine, bytes)).table, settings);
window.runGeo = (files, settings) => measure((engine) => geoTable(engine, files), settings);
