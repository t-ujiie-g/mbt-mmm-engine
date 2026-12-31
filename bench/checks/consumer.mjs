// The npm package packed and installed in an empty project: the examples of its README and guides typed
// and run in Node, those of the README in Chromium too (Vite); exits with 1 when a check fails (CI).
//   node bench/checks/consumer.mjs
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { chromium } from "playwright";
import { build, createServer, preview } from "vite";
import { examples } from "../lib/readme.mjs";
import { buildPackage, root } from "../lib/repo.mjs";
import { csv as funnelCsv } from "./chromium_funnel.mjs";

const GUIDES = ["data", "model", "results", "planning"];
const SETTINGS = { seed: 20261224, chains: 2, warmup: 40, draws: 20, multipliers: [0, 1] };
// A run is far shorter than this: a process that has not ended by then was kept alive by a worker.
const TIMEOUT_MS = 120_000;

const project = mkdtempSync(join(tmpdir(), "mbt-mmm-consumer-"));
const run = (command, args, cwd = project) => execFileSync(command, args, { cwd, encoding: "utf8", timeout: TIMEOUT_MS, maxBuffer: 2 ** 26, stdio: ["ignore", "pipe", "inherit"] });
const write = (file, text) => writeFileSync(join(project, file), text);

function install() {
  buildPackage();
  const [{ filename, files, size }] = JSON.parse(run("npm", ["pack", "--ignore-scripts", "--json", "--pack-destination", project], join(root, "npm")));
  write("package.json", JSON.stringify({ name: "consumer", private: true, type: "module" }));
  run("npm", ["install", "--offline", "--no-audit", "--no-fund", `./${filename}`]);
  assert.ok(["README.md", "LICENSE", "NOTICE"].every((name) => files.some((f) => f.path === name)));
  mkdirSync(join(project, "public"));
  const dataset = (from, to) => cpSync(join(root, "bench/fixtures/synthetic", from), join(project, to));
  dataset("weekly_3ch.csv", "weekly.csv");
  dataset("weekly_3ch.csv", "public/weekly.csv");
  dataset("geo_small.csv", "public/sales.csv");
  dataset("geo_small_national.csv", "public/television.csv");
  dataset("geo_small_population.csv", "public/people.csv");
  write("public/funnel.csv", funnelCsv());
  dataset("weekly_mixed.csv", "public/mixed.csv");
  dataset("daily_2ch.csv", "public/daily.csv");
  dataset("funnel_gaps.csv", "public/gaps.csv");
  write("public/campaigns.csv", campaignCsv());
  write("measure.ts", examples("npm/README.md", "ts").join("\n"));
  for (const guide of GUIDES) write(`${guide}.ts`, examples(`docs/${guide}.md`, "ts").join("\n"));
  console.log(`packed: ${files.length} files, ${Math.round(size / 1024)} KB`);
}

// An export of an ad platform: a row per week and campaign, the spend of weekly_3ch.csv.
function campaignCsv() {
  const [, ...weeks] = readFileSync(join(root, "bench/fixtures/synthetic/weekly_3ch.csv"), "utf8").trim().split("\n");
  const rows = weeks.flatMap((week) => {
    const [date, , search, social] = week.split(",");
    return [[date, "search brand", search / 4], [date, "search generic", (3 * search) / 4], [date, "social", social]];
  });
  return [["date", "campaign", "cost"], ...rows].map((row) => row.join(",")).join("\n") + "\n";
}

const IMPORT = 'import { measure, measureFunnel, measureRegions } from "./measure.ts";';
// The three examples on their files, which `read` gives, with the progress of the first.
const RESULT = `const sampler = ${JSON.stringify(SETTINGS)};
const progress = [];
const found = JSON.stringify({
  national: await measure(await read("weekly.csv"), sampler, (share) => progress.push(share)),
  regions: await measureRegions(await read("sales.csv"), await read("television.csv"), await read("people.csv"), sampler),
  funnel: await measureFunnel(await read("funnel.csv"), sampler),
  done: progress.at(-1),
});`;

function typed() {
  for (const [module, moduleResolution] of [["ESNext", "Bundler"], ["NodeNext", "NodeNext"]]) {
    write("tsconfig.json", JSON.stringify({ compilerOptions: { module, moduleResolution, target: "ES2022", lib: ["ES2022", "DOM"], types: [], strict: true, noEmit: true, noUnusedLocals: true, allowImportingTsExtensions: true }, files: ["measure.ts", ...GUIDES.map((guide) => `${guide}.ts`)] }));
    run(join(root, "npm/node_modules/.bin/tsc"), ["-p", "tsconfig.json"]);
  }
  console.log("typed, for a bundler and for Node");
}

function inNode() {
  const [example] = examples("npm/README.md", "js");
  write("example.mjs", example);
  assert.match(run("node", ["example.mjs"]), /name: 'search',\n    roi: \d/);
  write("main.mjs", `import { readFile } from "node:fs/promises";\n${IMPORT}\nconst read = (name) => readFile("public/" + name);\n${RESULT}\nprocess.stdout.write(found);\n`);
  const results = run("node", ["main.mjs"]);
  write("stopped.mjs", STOPPED);
  assert.deepEqual(JSON.parse(run("node", ["stopped.mjs"])), ["CancelledError", "WorkerError", "ENOENT"]);
  return results;
}

// Every function of the guides, on the synthetic files.
const GUIDED = `import { readFile } from "node:fs/promises";
import { Engine, modelOf, toReport } from "mbt-mmm";
import * as data from "./data.ts";
import * as models from "./model.ts";
import * as results from "./results.ts";
import * as planning from "./planning.ts";
const read = (name) => readFile("public/" + name);
const sampler = ${JSON.stringify(SETTINGS)};
const engine = await Engine.start();
const table = await data.prepareWeekly(engine, await read("mixed.csv"));
const [names, ...lines] = (await read("mixed.csv")).toString().trim().split("\\n").map((line) => line.split(","));
const rows = lines.map((line) => Object.fromEntries(line.map((cell, i) => [names[i], i === 0 ? cell : cell === "" ? null : Number(cell)])));
const roles = { kpi: "kpi", search: "spend", video_reach: "reach" };
const campaigns = await data.campaignSources(engine, await read("campaigns.csv"), [["search brand", "search"], ["search generic", "search"]]);
const why = await engine.readCsv(new TextEncoder().encode("a,b\\n1,2,3\\n")).then(() => null, data.explain);
const counted = await models.countModel(engine, table);
const model = await models.withSearchPrior(engine, modelOf(table));
const progress = [];
const run = await models.sampled(engine, model, sampler, (share) => progress.push(share));
const layers = await models.byGroup(engine, model, models.grouping, sampler);
const found = {
  campaigns: campaigns.map((c) => c.name),
  why,
  rows: [await data.sourcesOfRows(engine, rows, roles), await data.sourcesOf(engine, await read("mixed.csv"), roles)],
  report: await results.report(engine, table, model, run, sampler),
  warnings: await models.warnings(engine, table),
  counted: counted.channels.map((c) => c.priors?.roiMu ?? null),
  done: progress.at(-1),
  errors: await models.errors(engine, model, run, sampler),
  layers,
  grouped: toReport({ table, model, run, options: sampler, layers, periods: false }),
  sentences: run.results.channels.map(results.sentence),
  months: await results.monthly(engine, table, model, run),
  csv: results.table(run.results),
  more: await planning.moreSearch(engine, model, run, [0, 1, 2, 3]),
  returns: await planning.returns(engine, table, model, run),
  split: await planning.split(engine, model, run),
  month: await planning.splitMonth(engine, table, model, run, (await results.monthly(engine, table, model, run))[3].month),
  forecast: await planning.sameAgain(engine, model, run, 13),
  moves: await planning.testOnSearch(engine, model, run),
  sale: await planning.sale(engine, await read("daily.csv"), "2026-10-19", "2026-10-25", sampler),
};
// Three years of weeks whose sales have gaps, with one mediator, from the file to the report.
const gaps = await engine.prepare({
  sources: await data.sourcesOf(engine, await read("gaps.csv"), { sales: "kpi", tv_spend: "spend", video_spend: "spend", video_reach: "reach", video_frequency: "frequency", social_spend: "spend", searches: "mediator", demand: "control", promo: "control" }),
  channels: [
    { name: "tv", spend: ["tv_spend"] },
    { name: "video", spend: ["video_spend"], reach: "video_reach", frequency: "video_frequency" },
    { name: "social", spend: ["social_spend"] },
  ],
  mediators: [{ source: "searches", movedBy: ["tv", "video"] }],
  controls: [{ source: "demand", mean: true }, { source: "promo" }],
});
const gapped = modelOf(gaps);
const gappedRun = await engine.sample(gapped, sampler).result;
const regional = await data.sourcesOf(engine, await read("sales.csv"), { kpi: "kpi", search: "spend", social: "spend" });
const geos = await engine.readGeos("geo");
await engine.readCsv(await read("people.csv"));
const { names: people, index } = await engine.readGeos("geo");
const { table: regions } = await engine.prepareGeo({
  sources: regional.map((source) => ({ ...source, geos })),
  channels: ["search", "social"].map((name) => ({ name, spend: [name] })),
  population: { geos: index.map((i) => people[i]), values: (await engine.readNumbers("population")).values },
});
const regionalModel = modelOf(regions);
const regionalRun = await engine.sample(regionalModel, sampler).result;
found.byRegion = await results.byRegion(engine, regions, regionalModel, regionalRun);
found.pauses = await planning.pauseInHalf(engine, regionalModel, regionalRun, 0);
found.gaps = {
  table: { recorded: gaps.recorded, gaps: gaps.gaps.length },
  report: await results.report(engine, gaps, gapped, gappedRun, sampler),
  holdout: (await engine.holdout(gapped)).length,
};
engine.close();
process.stdout.write(JSON.stringify(found));
`;

function guides() {
  write("guides.mjs", GUIDED);
  const found = JSON.parse(run("node", ["guides.mjs"]).trim().split("\n").at(-1));
  assert.deepEqual(found.campaigns, ["search", "social"]);
  assert.equal(found.why, "extra_cells, line 2");
  assert.deepEqual(found.rows[0], found.rows[1]);
  const { channels, periods, spans, reallocation } = found.report;
  assert.deepEqual([channels.length, periods.length, spans.length, reallocation.channels.length], [4, 156, 36, 4]);
  assert.deepEqual(found.grouped.groups.map((g) => g.channels.length), [1, 2]);
  assert.deepEqual(found.grouped.channels.map((c) => c.label), found.layers.media.map((m) => m.label));
  assert.deepEqual(found.counted.map((mu) => mu !== null), [true, true, true, false]);
  assert.deepEqual([found.done, found.layers.groups.length, found.layers.media.length, found.sentences.length], [1, 2, 4, 4]);
  assert.ok(found.errors.held > 0 && found.months.length === 36 && found.forecast.predicted.length === 13);
  assert.ok(found.month.periods.length >= 4 && found.month.budget < found.split.budget / 10 && found.month.channels.every((c) => c.spendBefore === 0 || c.boundary >= 1));
  assert.ok(found.returns.length === 36 && found.returns.every((m) => m.spend > 0 && m.more.mean > m.brought.mean && m.label !== null));
  assert.ok(found.split.channels.every((c) => c.name !== "video" || c.spendAfter <= c.spendBefore * 1.0001));
  assert.deepEqual([found.moves.length, found.sale.event.days, found.sale.checks.length], [2, 7, 2]);
  assert.ok(found.pauses.length === 2 && found.pauses.every((p) => p.narrower > 0 && p.narrower < 1 && p.label !== "high"));
  assert.ok(found.byRegion.length === 5 && found.byRegion.every((r) => r.region && r.channels.length === 2 && r.channels.every((c) => c.sales > 0 && c.roi > 0 && c.label !== "high" && c.above <= 1)));
  const { table, report, holdout } = found.gaps;
  const missing = table.recorded.filter((known) => !known).length;
  assert.deepEqual([table.recorded.length, missing, table.gaps, report.data.gaps.length], [156, 25, 4, 4]);
  assert.deepEqual(report.periods.map((p) => p.recorded), table.recorded);
  assert.ok(report.periods.every((p) => (p.kpi === null) === !p.recorded && p.baseline !== null && p.channels.every((c) => c.contribution !== null)));
  assert.ok(report.channels.every((c) => c.roi.q50 > 0 && c.label) && report.mediators.length === 1 && holdout >= 14);
  console.log("Node: every function of the guides in docs/, and a KPI with gaps from its file to the report");
}

// A run cancelled, a worker script and a wasm that are not there: each rejects, and the process ends.
const STOPPED = `import { Engine } from "mbt-mmm";
const why = (promise) => promise.then(() => "resolved", (error) => error.code ?? error.name);
const kpi = Array.from({ length: 60 }, (_, t) => 100 + (t % 7));
const engine = await Engine.start({ wasmUrl: "node_modules/mbt-mmm/dist/engine.wasm" });
const sampling = engine.sample({ kpi, controls: [], channels: [], periodsPerYear: 52 }, { seed: 1, chains: 2 });
setTimeout(() => sampling.cancel(), 50);
const found = [await why(sampling.result), await why((await Engine.start({ workerUrl: "none.js" })).priorSteps()), await why(Engine.start({ wasmUrl: "none.wasm" }))];
engine.close();
process.stdout.write(JSON.stringify(found));
`;

async function inPage(browser, url) {
  const page = await browser.newPage();
  const errors = [];
  page.on("pageerror", (error) => errors.push(error.message));
  await page.goto(url);
  await page.waitForFunction(() => document.title !== "running", undefined, { timeout: TIMEOUT_MS }).catch((error) => errors.push(error.message));
  assert.deepEqual(errors, [], url);
  const text = await page.evaluate(() => document.body.textContent);
  await page.close();
  return text;
}

async function inVite(expected) {
  write("index.html", '<!doctype html><meta charset="utf-8"><title>running</title><body></body><script type="module" src="/main.js"></script>');
  write("main.js", `${IMPORT}\nconst read = async (name) => new Uint8Array(await (await fetch("/" + name)).arrayBuffer());\ntry {\n${RESULT}\n  document.body.textContent = found;\n} catch (error) {\n  document.body.textContent = String(error);\n}\ndocument.title = "done";\n`);
  const config = { root: project, configFile: false, logLevel: "warn" };
  const browser = await chromium.launch();
  try {
    const dev = await createServer({ ...config, server: { host: "127.0.0.1", port: 0 } });
    await dev.listen();
    const developed = await inPage(browser, dev.resolvedUrls.local[0]);
    await dev.close();
    assert.equal(developed, expected);
    console.log("Vite's dev server: identical to Node");
    await build(config);
    const served = await preview({ ...config, preview: { host: "127.0.0.1", port: 0 } });
    const built = await inPage(browser, served.resolvedUrls.local[0]);
    await served.close();
    assert.equal(built, expected);
    console.log("Vite's build: identical to Node");
  } finally {
    await browser.close();
  }
}

try {
  install();
  typed();
  const expected = inNode();
  const { national, regions, funnel, done } = JSON.parse(expected);
  assert.deepEqual([national, regions, funnel].map((channels) => channels.length), [3, 3, 2]);
  assert.deepEqual([done, funnel[1].throughSearches], [1, null]);
  assert.ok([...national, ...regions, ...funnel].every((c) => Number.isFinite(c.roi ?? c.total) && c.label));
  console.log("Node: the examples from their files to the results; the process ends by itself, after a cancelled run too");
  guides();
  await inVite(expected);
} finally {
  rmSync(project, { recursive: true, force: true });
}
