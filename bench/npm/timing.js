// The page of npm/timing.mjs: weekly_10ch.csv through the API of mbt-mmm as an application calls
// it, timed; then, after a reload, the project read back from OPFS and its run's fit.
import { Engine, Store, modelOf } from "/dist/index.js";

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

// From the file's bytes to a run kept in a project: each step's wall time.
window.runAndKeep = async (bytes, seed) => {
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
  const store = await Store.open();
  const project = await store.create("weekly_10ch", null);
  await store.addSource(project.id, "weekly_10ch.csv", Uint8Array.from(bytes), "utf-8");
  await store.savePrepared(project.id, table);
  let saved;
  [saved, ms.save] = await timed(() => store.saveRun(project.id, model, { seed }, run));
  store.close();
  const rhat = Math.max(...run.results.channels.map((c) => c.reliability.rhat));
  const ess = Math.min(...run.results.channels.map((c) => c.reliability.ess_bulk));
  return { projectId: project.id, runId: saved.id, ms, divergent: run.results.run.divergent, draws: run.results.run.draws, rhat_max: rhat, ess_bulk_min: ess, labels: run.results.channels.map((c) => c.reliability.label) };
};

// After a reload: what the results screen does when a kept project opens. The store opened, the
// list of runs, the run read back (its results are kept, not computed again), the engine started
// and the fit of the run worked out in a worker.
window.reopen = async (projectId, runId) => {
  const ms = {};
  const all = performance.now();
  let store;
  [store, ms.store_open] = await timed(() => Store.open());
  [, ms.runs] = await timed(() => store.runs(projectId));
  let stored;
  [stored, ms.run_read] = await timed(() => store.run(projectId, runId));
  ms.until_results = round(performance.now() - all);
  let engine;
  [engine, ms.engine_start] = await timed(() => Engine.start());
  [, ms.fit] = await timed(() => engine.fit(stored.config.model, stored.run));
  ms.until_fit = round(performance.now() - all);
  engine.close();
  await store.remove(projectId);
  store.close();
  return { ms, draws: stored.run.results.run.draws };
};
