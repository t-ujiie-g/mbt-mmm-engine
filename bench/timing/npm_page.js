// The page of npm.mjs: weekly_10ch.csv through the API of mbt-mmm as an application calls
// it, timed.
import { Engine, modelOf } from "/dist/index.js";

// weekly_10ch: the KPI, ten channels of spend and one control.
function specOf(header, days, columns) {
  const channels = header.slice(2, -1);
  const roles = ["kpi", ...channels.map(() => "spend"), "control"];
  return {
    sources: roles.map((role, i) => ({ name: header[i + 1], role, granularity: "week", days, values: columns[i] })),
    channels: channels.map((name) => ({ name, spend: [name], media: [], reach: null, frequency: null, kind: "other", outcome: false })),
    controls: [{ source: header[header.length - 1], mean: false, search_volume: false }],
    intervals: [],
  };
}

const round = (ms) => Math.round(ms * 10) / 10;
async function timed(f) {
  const start = performance.now();
  const value = await f();
  return [value, round(performance.now() - start)];
}

// From the file's bytes to a run and the plans on it: each step's wall time.
window.run = async (bytes, seed) => {
  const ms = {};
  let engine;
  [engine, ms.engine_start] = await timed(() => Engine.start());
  const [table, prepare] = await timed(async () => {
    const file = await engine.readCsv(Uint8Array.from(bytes));
    const dates = await engine.readDates(0);
    const columns = [];
    for (let c = 1; c < file.columns; c++) columns.push(Array.from((await engine.readNumbers(c)).values));
    return engine.prepare(specOf(file.header, dates.days, columns));
  });
  ms.read_and_prepare = prepare;
  const model = modelOf(table);
  [, ms.quick_results] = await timed(() => engine.quickResults(model));
  // The run: a worker per chain, the summary after the last.
  let firstProgress = null;
  const start = performance.now();
  const sampling = engine.sample(model, { seed });
  for await (const p of sampling) if (firstProgress === null && p) firstProgress = round(performance.now() - start);
  const run = await sampling.result;
  ms.run = round(performance.now() - start);
  ms.first_progress = firstProgress;
  [, ms.reallocation] = await timed(() => engine.reallocate(model, run));
  [, ms.fit] = await timed(() => engine.fit(model, run));
  engine.close();
  const rhat = Math.max(...run.results.channels.map((c) => c.reliability.rhat));
  const ess = Math.min(...run.results.channels.map((c) => c.reliability.ess_bulk));
  return { ms, divergent: run.results.run.divergent, draws: run.results.run.draws, rhat_max: rhat, ess_bulk_min: ess, labels: run.results.channels.map((c) => c.reliability.label) };
};

