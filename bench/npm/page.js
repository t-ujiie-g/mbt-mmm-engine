// The page of npm/chromium.mjs: weekly_3ch.csv from its bytes to the results through the API of
// mbt-mmm, as an application calls it.
import { CancelledError, Engine, FileTooLargeError, FormatError, MAX_FILE_BYTES, MAX_TEMPLATE_KEY, Store, modelOf, monthSpans, readResultFile, resultFileText, samplerSettings } from "/dist/index.js";

function specOf(header, days, columns) {
  const roles = ["kpi", "spend", "spend", "spend", "control"];
  return {
    sources: roles.map((role, i) => ({ name: header[i + 1], role, granularity: "week", days, values: columns[i] })),
    channels: header.slice(2, 5).map((name) => ({ name, spend: [name], media: [], reach: null, frequency: null, kind: "other", outcome: false })),
    controls: [{ source: header[5], mean: false, search_volume: false }],
    intervals: [],
  };
}

async function tableOf(engine, bytes) {
  const file = await engine.readCsv(Uint8Array.from(bytes));
  const dates = await engine.readDates(0);
  const columns = [];
  for (let c = 1; c < file.columns; c++) columns.push(Array.from((await engine.readNumbers(c)).values));
  const table = await engine.prepare(specOf(file.header, dates.days, columns));
  return { file, dates, table };
}

const plainFit = (fit) => ({ fitted: Array.from(fit.fitted), metrics: fit.metrics });

// The plans on a run: a reallocation by default and with bounds, a forecast with and without
// noise, a next move as before and with the first channel paused, the fit, and the holdout (its model sampled with the same settings).
async function plansOf(engine, model, run, settings) {
  const C = model.channels.length;
  const H = 4;
  const last = (series) => Array.from(series).slice(-H);
  const plan = { horizon: H, controls: [null], media: model.channels.map((c) => last(c.media)) };
  const holdout = await engine.holdout(model);
  const sampling = engine.sample(holdout.model, settings);
  const holdoutRun = await sampling.result;
  return {
    defaults: await engine.defaultReallocation(),
    reallocations: [
      await engine.reallocate(model, run),
      await engine.reallocate(model, run, { budget: 1e9, lower: new Array(C).fill(0.5), upper: new Array(C).fill(2), steps: 200 }),
    ],
    forecasts: [await engine.forecast(model, run, plan), await engine.forecast(model, run, { ...plan, controls: [last(model.controls[0])], noiseSeed: 7 })],
    nextMoves: await engine.nextMoves(model, run, [
      { ...plan, seed: 11 },
      { ...plan, media: plan.media.map((m, i) => (i === 0 ? m.map(() => 0) : m)), seed: 11 },
    ]),
    fit: plainFit(await engine.fit(model, run)),
    holdout: { length: holdout.length, periods: holdout.model.kpi.length, config: holdout.model.config },
    holdoutFit: plainFit(await engine.holdoutFit(model, holdout, holdoutRun)),
  };
}

window.runAll = async (bytes, settings) => {
  const engine = await Engine.start();
  const { file, dates, table } = await tableOf(engine, bytes);
  const model = modelOf(table);
  const mode = await engine.quick(model);
  const quick = await engine.quickResults(model);
  const sampling = engine.sample(model, settings);
  const progress = [];
  for await (const p of sampling) progress.push(p);
  const run = await sampling.result;
  const plans = await plansOf(engine, model, run, settings);
  const spendTotals = table.channels.map((c) => c.spend.reduce((a, b) => a + b, 0));
  const kpiTotal = table.kpi.reduce((a, b) => a + b, 0);
  const priors = {
    defaults: [await engine.defaultPriors("media"), await engine.defaultPriors("reach_frequency")],
    steps: await engine.priorSteps(),
    range: await engine.roiPriorFromRange(0.5, 3),
    estimate: await engine.roiPriorFromEstimate(1.8, 0.6),
    reading: await engine.roiPriorReading({ roi_mu: 0.2, roi_sd: 0.9 }, 1.5),
    paid: await engine.paidTotalPrior(kpiTotal, spendTotals),
    peaks: await engine.recurringPeaks(table.kpi, table.periods_per_year),
    calendar: await engine.calendarShares([table.kpi, ...table.channels.map((c) => c.media)], table.periods_per_year),
    refused: [await engine.roiPriorFromRange(3, 0.5), await engine.roiPriorFromEstimate(1, 0), await engine.roiPriorReading({ roi_mu: 0, roi_sd: 0 }), await engine.paidTotalPrior(kpiTotal, [])],
  };
  // The result files, written and read back as an agency reads them.
  const files = [];
  for (const level of ["index", "amounts"]) {
    const file = await engine.resultFile({ model, results: run.results, sampler: samplerSettings(settings), table }, level);
    const text = resultFileText(file);
    files.push({ text, back: resultFileText(readResultFile(new TextEncoder().encode(text))) });
  }
  const spans = await engine.spans(model, run, monthSpans(table));
  // The response curves over every period and over the busiest months of the first year together.
  const months = monthSpans(table);
  const busy = [months[1], months[6], months[10]].flatMap((m) => Array.from({ length: m.periods }, (_, k) => m.first + k));
  const periodCurves = {
    whole: await engine.periodCurves(model, run, Array.from({ length: table.kpi.length }, (_, t) => t), [0, 1, 2]),
    busy: await engine.periodCurves(model, run, busy, [0, 1, 2]),
    trial: await engine.periodTrial(model, run, busy, model.channels.map((_, i) => (i === 0 ? 2 : 1))),
    same: await engine.periodTrial(model, run, busy, model.channels.map(() => 1)),
    refused: await engine.periodTrial(model, run, [], model.channels.map(() => 1)).then(() => null, (e) => e.name),
  };
  engine.close();
  return {
    ...plans,
    spans,
    periodCurves,
    priors,
    quick: { mode: Array.from(quick.mode), channels: quick.channels },
    files,
    file,
    granularity: dates.granularity,
    table,
    mode: Array.from(mode),
    progress,
    chains: run.chains.map((c) => ({ draws: Array.from(c.draws), divergent: c.divergent, step: c.step })),
    results: run.results,
  };
};

window.cancelRun = async (bytes, settings) => {
  // The wasm given as bytes, as a page that may not fetch it gives it.
  const engine = await Engine.start({ wasm: await (await fetch("/dist/engine.wasm")).arrayBuffer() });
  const { table } = await tableOf(engine, bytes);
  const controller = new AbortController();
  const sampling = engine.sample(modelOf(table), { ...settings, signal: controller.signal });
  let seen = 0;
  for await (const p of sampling) {
    seen++;
    if (p.done.some((n) => n > 0)) {
      controller.abort();
      break;
    }
  }
  try {
    await sampling.result;
    return { seen, outcome: "finished" };
  } catch (error) {
    return { seen, outcome: error instanceof CancelledError ? "cancelled" : String(error) };
  } finally {
    engine.close();
  }
};

window.refusals = async (bytes) => {
  const engine = await Engine.start();
  const out = {};
  try {
    await engine.readCsv(new TextEncoder().encode('a,b\n"1,2\n'));
  } catch (error) {
    out.csv = { name: error.name, code: error.code, detail: error.detail };
  }
  const { table } = await tableOf(engine, bytes);
  // Split by the promo column, as long rows are; then the file forgotten, and one too large.
  const file = await engine.readCsv(Uint8Array.from(bytes));
  const days = (await engine.readDates(0)).days;
  const kpi = (await engine.readNumbers(1)).values;
  const split = await engine.split(file.columns - 1, days, kpi);
  out.split = { names: split.names, days: split.days.length, series: split.series.map((s) => s.length) };
  await engine.dropCsv();
  try {
    await engine.readNumbers(1);
  } catch (error) {
    out.dropped = { name: error.name, code: error.code };
  }
  try {
    await engine.readCsv(new Uint8Array(MAX_FILE_BYTES + 1));
  } catch (error) {
    out.tooLarge = error instanceof FileTooLargeError;
  }
  try {
    await engine.prepare({ sources: [], channels: [], controls: [], intervals: [] });
  } catch (error) {
    out.prepare = { name: error.name, code: error.code, detail: error.detail };
  }
  try {
    await engine.quick({ ...modelOf(table), kpi: table.kpi.map(() => 1) });
  } catch (error) {
    out.model = { name: error.name, code: error.code };
  }
  // A channel that spends in the last period alone: the periods before cannot make a model.
  const late = modelOf(table);
  const only = (series) => series.map((_, t) => (t === series.length - 1 ? 1 : 0));
  late.channels[0] = { ...late.channels[0], spend: only(late.channels[0].spend), media: only(late.channels[0].media) };
  out.holdout = await engine.holdout(late);
  engine.close();
  return out;
};
// Samples weekly_3ch and keeps the project: its file, prepared table and run.
window.storeRun = async (bytes, settings) => {
  const engine = await Engine.start();
  const { table } = await tableOf(engine, bytes);
  const model = modelOf(table);
  const run = await engine.sample(model, settings).result;
  const reallocation = await engine.reallocate(model, run);
  engine.close();
  const store = await Store.open();
  const project = await store.create("weekly_3ch", { roles: ["kpi"] });
  await store.addSource(project.id, "weekly_3ch.csv", Uint8Array.from(bytes), "utf-8");
  await store.savePrepared(project.id, table);
  const saved = await store.saveRun(project.id, model, settings, run);
  store.close();
  return { projectId: project.id, runId: saved.id, results: run.results, chains: run.chains.map((c) => Array.from(c.draws)), reallocation };
};

// After a reload: the project and its run read back with no engine started, then a plan from the
// stored draws; then export, delete, import, a refused file, and a run that no longer matches.
window.reopen = async (projectId, runId, bytes) => {
  const store = await Store.open();
  const out = {};
  out.projects = (await store.projects()).map((p) => ({ id: p.id, name: p.name, sources: p.sources, state: p.state }));
  out.runs = (await store.runs(projectId)).map((r) => ({ id: r.id, current: r.current, sampler: r.config.sampler }));
  const stored = await store.run(projectId, runId);
  out.results = stored.run.results;
  out.chains = stored.run.chains.map((c) => Array.from(c.draws));
  out.source = Array.from(await store.source(projectId, "0"));
  out.wasmFetches = performance.getEntriesByType("resource").filter((r) => r.name.endsWith("engine.wasm")).length;
  const engine = await Engine.start();
  out.reallocation = await engine.reallocate(stored.config.model, stored.run);
  engine.close();

  const file = await store.export(projectId);
  await store.remove(projectId);
  out.afterRemove = (await store.projects()).length;
  const imported = await store.import(file);
  out.imported = { name: imported.name, sameId: imported.id === projectId };
  const back = await store.run(imported.id, runId);
  out.importedResults = back.run.results;
  out.importedChains = back.run.chains.map((c) => Array.from(c.draws));
  out.reexported = Array.from(await store.export(imported.id)).length === file.length;

  const broken = file.slice(0, file.length - 1);
  const tampered = file.slice();
  // A byte of the summary of the run, the last file: its JSON no longer parses or checks.
  tampered[tampered.length - 2] = 0x7b;
  out.refused = [];
  for (const bad of [broken, tampered, new Uint8Array(4)]) {
    try {
      await store.import(bad);
      out.refused.push("imported");
    } catch (error) {
      out.refused.push(error instanceof FormatError ? "FormatError" : String(error));
    }
  }
  out.afterRefusals = (await store.projects()).length;

  // Renamed, a source removed, a run that is incomplete or unreadable left out, a run removed.
  out.renamed = (await store.update(imported.id, { name: "renamed", state: { roles: [] } })).name;
  out.renamedBack = (await store.project(imported.id)).state;
  await store.removeSource(imported.id, "0");
  await store.removeSource(imported.id, "0");
  out.sourcesAfterRemove = (await store.project(imported.id)).sources.length;
  const root = await navigator.storage.getDirectory();
  let runs = root;
  for (const name of ["mbt-mmm", "v1", "projects", imported.id, "runs"]) runs = await runs.getDirectoryHandle(name);
  const put = async (dir, name, text) => {
    const w = await (await dir.getFileHandle(name, { create: true })).createWritable();
    await w.write(text);
    await w.close();
  };
  await put(await runs.getDirectoryHandle("incomplete", { create: true }), "config.json", "{}");
  const unreadable = await runs.getDirectoryHandle("unreadable", { create: true });
  await put(unreadable, "config.json", "{");
  await put(unreadable, "summary.json", "{}");
  out.listedWithBroken = (await store.runs(imported.id)).map((r) => r.id);
  try {
    await store.saveRun(imported.id, back.config.model, { ...back.config.sampler, chains: 3 }, back.run);
  } catch (error) {
    out.chainMismatch = error instanceof RangeError;
  }
  const second = await store.saveRun(imported.id, back.config.model, back.config.sampler, back.run);
  await store.removeRun(imported.id, second.id);
  out.afterRemoveRun = (await store.runs(imported.id)).map((r) => r.id);
  // An id that is not a name the store writes reaches nothing.
  out.badIds = [];
  for (const call of [() => store.run(imported.id, ".."), () => store.source("a/b", "0"), () => store.removeRun(imported.id, ""), () => store.remove(".")]) {
    try {
      await call();
      out.badIds.push("done");
    } catch (error) {
      out.badIds.push(error instanceof TypeError ? "TypeError" : String(error));
    }
  }

  // A changed table leaves the run, which no longer belongs to it.
  const prepared = await store.prepared(imported.id);
  await store.savePrepared(imported.id, { ...prepared.table, kpi: prepared.table.kpi.map((v) => v + 1) });
  out.staleRuns = (await store.runs(imported.id)).map((r) => r.current);
  out.persistence = typeof (await store.persistence()).persisted;
  await store.remove(imported.id);
  store.close();
  return out;
};

// Templates: saved, replaced, ordered and removed across reloads of the store; a damaged file read
// as none and replaced by a save; a project's export, removal and import leave them as they are.
window.templates = async (bytes) => {
  const keys = (list) => list.map((t) => t.key);
  const out = {};
  let store = await Store.open();
  out.empty = await store.templates();
  await store.saveTemplate("b", { spend: "cost" });
  await store.saveTemplate("a", [1, 2]);
  await store.saveTemplate("b", { spend: "費用" });
  out.saved = (await store.templates()).map((t) => ({ key: t.key, value: t.value }));
  // Saves made at once are each kept.
  await Promise.all(["c", "d", "e"].map((k) => store.saveTemplate(k, k)));
  await store.removeTemplate("a");
  await store.removeTemplate("missing");
  store.close();
  store = await Store.open();
  out.reopened = keys(await store.templates()).sort();
  try {
    await store.saveTemplate("k".repeat(MAX_TEMPLATE_KEY + 1), 1);
    out.longKey = "saved";
  } catch (error) {
    out.longKey = error instanceof RangeError ? "RangeError" : String(error);
  }

  const before = await store.templates();
  const project = await store.create("templates", null);
  await store.addSource(project.id, "weekly_3ch.csv", Uint8Array.from(bytes), "utf-8");
  const file = await store.export(project.id);
  await store.remove(project.id);
  const imported = await store.import(file);
  out.projects = (await store.projects()).length;
  await store.remove(imported.id);
  out.unchangedByProjects = JSON.stringify(await store.templates()) === JSON.stringify(before);

  let base = await navigator.storage.getDirectory();
  for (const name of ["mbt-mmm", "v1"]) base = await base.getDirectoryHandle(name);
  out.damaged = [];
  for (const text of ["{", '{"format":"mbt-mmm-templates","version":2,"templates":[]}', '{"format":"mbt-mmm-templates","version":1,"templates":[{"key":"k","value":{"__proto__":{}},"updated":1}]}']) {
    const w = await (await base.getFileHandle("templates.json", { create: true })).createWritable();
    await w.write(text);
    await w.close();
    out.damaged.push((await store.templates()).length);
  }
  await store.saveTemplate("after", true);
  out.afterDamage = (await store.templates()).map((t) => ({ key: t.key, value: t.value }));
  await base.removeEntry("templates.json");
  out.missing = await store.templates();
  store.close();
  return out;
};

// A daily event trial through the preparation of a model of days and the evaluation of its event.
window.evaluateEvent = async (trial, settings) => {
  const engine = await Engine.start();
  const days = trial.days;
  const range = (d) => [days[d.start], days[d.start + d.length - 1]];
  const prepare = (intervals) =>
    engine.prepare({
      sources: [
        { name: "sales", role: "kpi", granularity: "day", days, values: trial.kpi },
        { name: "ads", role: "spend", granularity: "day", days, values: trial.spend },
      ],
      channels: [{ name: "ads", spend: ["ads"], media: [], reach: null, frequency: null, kind: "other", outcome: false }],
      controls: [],
      intervals,
      kpi_outcome: false,
      daily: true,
    });
  const table = await prepare(trial.declared.map((d, i) => ({ name: `declared ${i}`, ranges: [range(d)] })));
  const model = modelOf(table);
  // Events the package refuses before any run: too early, past the data, on a model not of days.
  const refused = [];
  for (const [m, event, own, after, columns] of [
    [model, { first: 3, days: 7 }],
    [model, { first: trial.event.start, days: trial.kpi.length }],
    [model, { first: trial.event.start, days: 1.5 }],
    [{ ...model, periodsPerYear: 52 }, { first: trial.event.start, days: trial.event.length }],
    [model, { first: trial.event.start, days: trial.event.length }, model.controls.length],
    [model, { first: trial.event.start, days: 0 }],
    [model, { first: trial.event.start, days: trial.event.length }, undefined, trial.kpi.length],
    [model, { first: trial.event.start, days: trial.event.length }, undefined, 0, [model.controls.length]],
    [model, { first: trial.event.start, days: trial.event.length }, 0, 0, [0]],
  ]) {
    try {
      await engine.evaluateEvent(m, event, { seed: 1, sampler: settings.sampler, own, after, columns });
      refused.push(null);
    } catch (e) {
      refused.push(e.name);
    }
  }
  const found = await engine.evaluateEvent(model, { first: trial.event.start, days: trial.event.length }, {
    seed: settings.seed,
    after: 7,
    declared: trial.declared.map((d) => [d.start, d.length]),
    sampler: settings.sampler,
    checkSampler: settings.sampler,
  });
  // The event declared under the name of the declared event of the history: one period, two ranges.
  const recurring = modelOf(await prepare([{ name: "sale", ranges: [range(trial.declared[0]), range(trial.event)] }]));
  const own = await engine.evaluateEvent(recurring, { first: trial.event.start, days: trial.event.length }, {
    seed: settings.seed,
    own: recurring.controls.length - 1,
    sampler: settings.sampler,
    checkSampler: settings.sampler,
  });
  // Two columns: one that follows the KPI through a noise, and one that has nothing to do with it.
  const follows = trial.kpi.map((v, t) => v + 400 * Math.sin(12.9898 * t * t));
  const apart = trial.kpi.map((_, t) => 100 + 10 * Math.sin(7.7 * t * t));
  const moved = await engine.evaluateEvent({ ...model, controls: [...model.controls, apart, follows] }, { first: trial.event.start, days: trial.event.length }, {
    seed: settings.seed,
    declared: trial.declared.map((d) => [d.start, d.length]),
    columns: [model.controls.length, model.controls.length + 1],
    sampler: settings.sampler,
    checkSampler: { chains: 1, warmup: 20, draws: 20 },
  });
  // One day with one day after it, the last of the data; a channel by its reach (below 1 a day) and
  // frequency, one that starts on the day, the day's own period and a control that is the KPI.
  const T = trial.kpi.length;
  const first = T - 2;
  const [ads] = model.channels;
  const series = (f) => Array.from({ length: T }, (_, t) => f(t));
  const reach = series((t) => (t % 3 === 0 ? 0.9 : 0.2));
  // The plan of the day as it reaches the worker.
  const post = Worker.prototype.postMessage;
  let sent = null;
  Worker.prototype.postMessage = function (message, ...rest) {
    const { plan } = message;
    if (plan?.actual?.length === 2) sent ??= plan;
    return post.call(this, message, ...rest);
  };
  const edge = await engine.evaluateEvent(
    {
      ...model,
      channels: [ads, { ...ads, name: "late", spend: series((t) => (t < first ? 0 : 5)), media: series((t) => (t < first ? 0 : 5)) }, { ...ads, name: "video", variable: "reach_frequency", media: reach, frequency: series((t) => (t % 2 === 0 ? 2 : 4)) }],
      controls: [...model.controls, trial.kpi, series((t) => (t === first ? 1 : 0))],
    },
    { first, days: 1 },
    { seed: settings.seed, after: 1, own: model.controls.length + 1, declared: trial.declared.map((d) => [d.start, d.length]), sampler: settings.sampler, checkSampler: settings.sampler },
  );
  Worker.prototype.postMessage = post;
  engine.close();
  return { period: table.period, firstWeekday: model.firstWeekday, found, refused, own, moved: { ...moved, follows: model.controls.length + 1, usual: follows.slice(trial.event.start - 56, trial.event.start).reduce((a, b) => a + b, 0) / 56 }, edge: { ...edge, frequency: sent.frequency, reachPace: reach.slice(first - 56, first).reduce((a, b) => a + b, 0) / 56, kpiControl: model.controls.length } };
};

// Under connect-src 'none': the engine given as bytes, and a fetch refused.
window.strictRun = async (bytes, wasmBytes, settings) => {
  let fetchRefused = false;
  try {
    await fetch("/dist/engine.wasm");
  } catch {
    fetchRefused = true;
  }
  const engine = await Engine.start({ wasm: Uint8Array.from(wasmBytes) });
  const { table } = await tableOf(engine, bytes);
  const run = await engine.sample(modelOf(table), settings).result;
  engine.close();
  return { fetchRefused, results: run.results };
};

document.title = "ready";
