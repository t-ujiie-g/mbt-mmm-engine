// The page of npm.mjs: weekly_10ch.csv, and the files of geo_skewed, through the API of mbt-mmm as an
// application calls it, timed.
import { Engine, isGeoModel, modelOf } from "/dist/index.js";

// weekly_10ch: the KPI, ten channels of spend and one control.
function specOf(header, days, columns) {
  const channels = header.slice(2, -1);
  const roles = ["kpi", ...channels.map(() => "spend"), "control"];
  return {
    sources: roles.map((role, i) => ({ name: header[i + 1], role, granularity: "week", days, values: columns[i] })),
    channels: channels.map((name) => ({ name, spend: [name], media: [], reach: null, frequency: null, kind: "other", outcome: false })),
    controls: [{ source: header[header.length - 1], mean: false, searchVolume: false }],
    intervals: [],
  };
}

const round = (ms) => Math.round(ms * 10) / 10;
async function timed(f) {
  const start = performance.now();
  const value = await f();
  return [value, round(performance.now() - start)];
}

// The sources of a file by the role of each column, with the geo of each row when it has the column.
async function sourcesOf(engine, bytes, roles) {
  const file = await engine.readCsv(Uint8Array.from(bytes));
  const { days, granularity } = await engine.readDates(0);
  const geos = file.header.includes("geo") ? await engine.readGeos(file.header.indexOf("geo")) : null;
  const sources = [];
  for (const [name, role] of Object.entries(roles)) {
    const { values } = await engine.readNumbers(file.header.indexOf(name));
    sources.push({ name, role, granularity, days, values, geos });
  }
  return sources;
}

// geo_skewed: 10 geos, two channels of spend per geo, a national one and one by reach and frequency.
async function geoTable(engine, files) {
  const channel = (name) => ({ name, spend: [name], media: [], reach: null, frequency: null, kind: "other", outcome: false });
  const sources = [
    ...(await sourcesOf(engine, files.local, { kpi: "kpi", search: "spend", social: "spend", video_spend: "spend", video_reach: "reach", video_frequency: "frequency", temperature: "control" })),
    ...(await sourcesOf(engine, files.national, { tv: "spend", holiday: "control" })),
  ];
  await engine.readCsv(Uint8Array.from(files.population));
  const { names, index } = await engine.readGeos(0);
  const { values } = await engine.readNumbers(1);
  const { table } = await engine.prepareGeo({
    sources,
    channels: [channel("search"), channel("social"), channel("tv"), { ...channel("video"), spend: ["video_spend"], reach: "video_reach", frequency: "video_frequency" }],
    controls: [
      { source: "temperature", mean: true, searchVolume: false },
      { source: "holiday", mean: false, searchVolume: false },
    ],
    intervals: [],
    kpiOutcome: false,
    population: { geos: index.map((i) => names[i]), values },
  });
  return table;
}

async function nationalTable(engine, bytes) {
  const file = await engine.readCsv(Uint8Array.from(bytes));
  const dates = await engine.readDates(0);
  const columns = [];
  for (let c = 1; c < file.columns; c++) columns.push(Array.from((await engine.readNumbers(c)).values));
  return engine.prepare(specOf(file.header, dates.days, columns));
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

window.run = (bytes, settings) => measure((engine) => nationalTable(engine, bytes), settings);
window.runGeo = (files, settings) => measure((engine) => geoTable(engine, files), settings);
