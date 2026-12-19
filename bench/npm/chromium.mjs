// The npm package in Chromium: weekly_3ch.csv from its bytes to the results through the API of
// mbt-mmm (npm/), against the same steps through the engine's exports in Node (identical draws and
// results, bit for bit), with its progress, cancellation and refusals, under a content security
// policy, and with no request but the page's own files. Exits with 1 when a check fails. Records
// no time.
//
//   [BROWSER=firefox|webkit] node npm/chromium.mjs        (from bench/; builds npm/ first)
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { createServer } from "node:http";
import { join } from "node:path";
import { tmpdir } from "node:os";
import * as playwright from "playwright";
import { root } from "../lib/harness.mjs";
import * as engine from "../../engine_worker/js/engine.mjs";
import { instantiate } from "../../engine_worker/js/host.mjs";
import { resultFile, resultFileText } from "../../npm/src/result.ts";
import { samplerSettings } from "../../npm/src/settings.ts";

execFileSync("npm", ["run", "build"], { cwd: join(root, "npm"), stdio: "inherit" });
const dist = join(root, "npm/dist");
const csv = readFileSync(join(root, "bench/fixtures/synthetic/weekly_3ch.csv"));
// Small enough for CI; the defaults run on the dev machine.
const SETTINGS = { seed: 20261207, chains: 2, warmup: 40, draws: 20, targetAccept: 0.95, multipliers: [0, 0.5, 1, 1.5, 2] };

// The policy an application is served with, but for connect-src, which lets the page fetch the
// engine wasm from its own origin.
const CSP = "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; worker-src 'self'; connect-src 'self'";
const FILES = {
  "/": ["text/html", '<!doctype html><meta charset="utf-8"><title>loading</title><script type="module" src="/page.js"></script>'],
  "/page.js": ["text/javascript", readFileSync(join(root, "bench/npm/page.js"))],
  "/dist/index.js": ["text/javascript", readFileSync(join(dist, "index.js"))],
  "/dist/worker.js": ["text/javascript", readFileSync(join(dist, "worker.js"))],
  "/dist/engine.wasm": ["application/wasm", readFileSync(join(dist, "engine.wasm"))],
};
// The policy itself (VISION §4-1): nothing to connect to. The page is given the engine as bytes.
const STRICT = CSP.replace("connect-src 'self'", "connect-src 'none'");
async function serve(policy) {
  const server = createServer((request, response) => {
    const file = request.method === "GET" ? FILES[request.url] : undefined;
    if (!file) return response.writeHead(404).end();
    response.writeHead(200, { "content-type": file[0], "content-security-policy": policy }).end(file[1]);
  });
  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  return { server, origin: `http://127.0.0.1:${server.address().port}` };
}
const { server, origin } = await serve(CSP);
const strict = await serve(STRICT);

// The same steps through the exports, in Node.
function inNode() {
  const wasm = readFileSync(join(dist, "engine.wasm"));
  return instantiate(wasm).then((e) => {
    const file = engine.readCsv(e, new Uint8Array(csv));
    const dates = engine.readDates(e, 0);
    const columns = [1, 2, 3, 4, 5].map((c) => Array.from(engine.readNumbers(e, c).values));
    const roles = ["kpi", "spend", "spend", "spend", "control"];
    const table = engine.prepare(e, {
      sources: roles.map((role, i) => ({ name: file.header[i + 1], role, granularity: "week", days: dates.days, values: columns[i] })),
      channels: file.header.slice(2, 5).map((name) => ({ name, spend: [name], media: [], reach: null, frequency: null, kind: "other", outcome: false })),
      controls: [{ source: file.header[5], mean: false, search_volume: false }],
      intervals: [],
    });
    const model = {
      kpi: table.kpi,
      controls: table.controls.map((c) => c.values),
      channels: table.channels.map((c) => ({ ...c })),
      periodsPerYear: table.periods_per_year,
    };
    const sum = (values) => values.reduce((a, b) => a + b, 0);
    const priors = {
      defaults: [engine.defaultPriors(e, "media"), engine.defaultPriors(e, "reach_frequency")],
      steps: engine.priorSteps(e),
      range: engine.roiPriorFromRange(e, 0.5, 3),
      estimate: engine.roiPriorFromEstimate(e, 1.8, 0.6),
      reading: engine.roiPriorReading(e, { roi_mu: 0.2, roi_sd: 0.9 }, 1.5),
      paid: engine.paidTotalPrior(e, sum(table.kpi), table.channels.map((c) => sum(c.spend))),
      peaks: engine.recurringPeaks(e, table.kpi, table.periods_per_year),
      calendar: [table.kpi, ...table.channels.map((c) => c.media)].map((s) => engine.calendarShare(e, s, table.periods_per_year)),
      refused: [null, null, null, null],
    };
    engine.build(e, model);
    const mode = Array.from(engine.quick(e));
    const atMode = engine.summarise(e, [{ draws: Float64Array.from(mode), divergent: 0 }], [1], table.kpi.length, table.channels.length);
    const quick = { mode, channels: atMode.channels.map((c, i) => ({ name: table.channels[i].name, contribution: c.contribution.mean, roi: c.roi.mean, share: c.share.mean })) };
    engine.build(e, model);
    const chains = [];
    for (let chain = 0; chain < SETTINGS.chains; chain++) {
      engine.build(e, model);
      chains.push(engine.chain(e, { ...SETTINGS, chain }));
    }
    engine.build(e, model);
    const results = engine.summarise(e, chains, SETTINGS.multipliers, table.kpi.length, table.channels.length);
    results.channels.forEach((c, i) => (c.name = table.channels[i].name));
    const C = model.channels.length;
    results.layers = engine.layers(e, new Array(C).fill(-1), C);
    const H = 4;
    const last = (series) => Array.from(series).slice(-H);
    const plan = { horizon: H, controls: [null], media: model.channels.map((c) => last(c.media)) };
    const plainFit = (fit) => ({ fitted: Array.from(fit.fitted), metrics: fit.metrics });
    const pooled = (m, runChains) => {
      engine.build(e, m);
      engine.pool(e, runChains);
    };
    pooled(model, chains);
    const named = (found) => (found.channels.forEach((c, i) => (c.name = table.channels[i].name)), found);
    const reallocations = [
      named(engine.reallocate(e, C)),
      named(engine.reallocate(e, C, { budget: 1e9, lower: new Array(C).fill(0.5), upper: new Array(C).fill(2), steps: 200 })),
    ];
    const forecasts = [engine.forecast(e, 1, C, plan), engine.forecast(e, 1, C, { ...plan, controls: [last(model.controls[0])], noiseSeed: 7 })];
    const nextMoves = [engine.nextMove(e, 1, C, { ...plan, seed: 11 }), engine.nextMove(e, 1, C, { ...plan, media: plan.media.map((m, i) => (i === 0 ? m.map(() => 0) : m)), seed: 11 })];
    const fit = plainFit(engine.fit(e, table.kpi.length));
    // The holdout: the earlier periods with the baseline of the whole, sampled as the run was.
    const T = table.kpi.length;
    const length = engine.holdoutLength(e, T);
    const n = T - length;
    const head = (series) => series.slice(0, n);
    const tail = (series) => series.slice(n);
    const config = engine.defaultConfig(e, T, model.periodsPerYear);
    const early = { ...model, config, kpi: head(model.kpi), controls: model.controls.map(head), channels: model.channels.map((c) => ({ ...c, spend: head(c.spend), media: head(c.media) })) };
    const earlyChains = [];
    for (let chain = 0; chain < SETTINGS.chains; chain++) {
      engine.build(e, early);
      earlyChains.push(engine.chain(e, { ...SETTINGS, chain }));
    }
    pooled(early, earlyChains);
    const held = engine.forecast(e, 1, C, { horizon: length, controls: model.controls.map(tail), media: model.channels.map((c) => tail(c.media)) });
    const fitted = held.expected.map((s) => s.mean);
    return {
      table,
      mode,
      chains: chains.map((c) => ({ draws: Array.from(c.draws), divergent: c.divergent, step: c.step })),
      results,
      files: ["index", "amounts"].map((level) => resultFileText(resultFile({ model, results, sampler: samplerSettings(SETTINGS), table }, level))),
      defaults: engine.defaultReallocation(e),
      priors,
      quick,
      reallocations,
      forecasts,
      nextMoves,
      fit,
      holdout: { length, periods: n, config },
      holdoutFit: { fitted, metrics: engine.fitMetrics(e, tail(model.kpi), fitted) },
    };
  });
}

// BROWSER=firefox or BROWSER=webkit runs the same checks in that engine (Chromium by default).
const browserName = process.env.BROWSER ?? "chromium";
if (!["chromium", "firefox", "webkit"].includes(browserName)) throw new Error(`BROWSER: chromium, firefox or webkit, not ${browserName}`);
// WebKit has no origin private file system in a context that keeps nothing (as Safari's private
// browsing): it runs in a context with a profile of its own, removed at the end.
const profile = browserName === "webkit" ? mkdtempSync(join(tmpdir(), "mbt-mmm-webkit-")) : null;
const browser = profile ? null : await playwright[browserName].launch();
const newContext = (options) =>
  profile ? playwright.webkit.launchPersistentContext(profile, options) : browser.newContext(options);
let failed = false;
let context;
try {
  context = await newContext({});
  const requests = [];
  context.on("request", (r) => requests.push({ method: r.method(), url: r.url() }));
  const page = await context.newPage();
  const violations = [];
  // Firefox's own favicon loader (a `resource:///` module, not the page) asks for /favicon.ico and
  // is refused by the page's policy: that message is the browser's, not a violation by the page.
  page.on("console", (m) => /Content.Security.Policy/i.test(m.text()) && !m.text().includes("resource:///") && violations.push(m.text()));
  page.on("pageerror", (error) => violations.push(String(error)));
  await page.goto(origin + "/");
  await page.waitForFunction(() => document.title === "ready");

  const got = await page.evaluate(([bytes, settings]) => window.runAll(bytes, settings), [Array.from(csv), SETTINGS]);
  const want = await inNode();
  assert.equal(got.granularity, "week");
  assert.deepEqual(got.file.header, ["date", "kpi", "search", "social", "video", "promo"]);
  assert.equal(got.file.encoding, "utf-8");
  assert.deepEqual(got.table, want.table);
  assert.deepEqual(got.mode, want.mode);
  assert.deepEqual(got.chains, want.chains);
  assert.deepEqual(got.results, want.results);
  for (const key of ["defaults", "priors", "quick", "reallocations", "forecasts", "nextMoves", "fit", "holdout", "holdoutFit"]) assert.deepEqual(got[key], want[key], key);
  assert.equal(got.forecasts[0].predicted, null);
  assert.deepEqual(got.forecasts[1].assumed, [false]);
  assert.equal(got.holdoutFit.fitted.length, got.holdout.length);
  assert.deepEqual(got.files.map((f) => f.text), want.files);
  for (const f of got.files) assert.equal(f.back, f.text);
  // The index file carries no amount of KPI: not the KPI's total, nor any period's value.
  const index = JSON.parse(got.files[0].text);
  assert.equal(index.amounts, null);
  const kpiTotal = want.table.kpi.reduce((a, b) => a + b, 0);
  const numbersIn = (v) => (typeof v === "number" ? [v] : typeof v === "object" && v !== null ? Object.values(v).flatMap(numbersIn) : []);
  for (const v of numbersIn(index)) assert.ok(v !== kpiTotal && !want.table.kpi.includes(v), `${v} is an amount of KPI`);
  // The months of the run: what falls in them adds up to each channel's total, and each carries
  // its channel's label.
  assert.ok(got.spans.length >= 35 && got.spans.length <= 37);
  assert.equal(got.spans.reduce((n, s) => n + s.span.periods, 0), want.table.kpi.length);
  got.results.channels.forEach((c, i) => {
    const sum = got.spans.reduce((a, s) => a + s.channels[i].contribution.mean, 0);
    assert.ok(Math.abs(sum - c.contribution.mean) <= 1e-9 * Math.abs(c.contribution.mean), `${sum} vs ${c.contribution.mean}`);
    for (const s of got.spans) assert.equal(s.channels[i].label, c.reliability.label);
  });
  // The response curves over every period are 0 at 0, the channel's contribution at 1, inside the
  // spend seen up to 1; over three months together they are the activity of those months, and
  // every curve carries its channel's label.
  for (const c of got.periodCurves.whole) {
    const r = got.results.channels[c.channel];
    assert.equal(c.curve[0].q50, 0);
    assert.ok(Math.abs(c.curve[1].mean - r.contribution.mean) <= 1e-9 * Math.abs(r.contribution.mean), `${c.curve[1].mean} vs ${r.contribution.mean}`);
    assert.equal(c.boundary, 1);
    assert.equal(c.label, r.reliability.label);
  }
  for (const c of got.periodCurves.busy) {
    assert.ok(c.curve[2].mean > c.curve[1].mean && c.curve[1].mean > 0 && c.boundary >= 1);
    assert.equal(c.label, got.results.channels[c.channel].reliability.label);
  }
  assert.equal(got.periodCurves.whole.length, got.results.channels.length);
  // Amounts tried over the same months: nothing changes at the present spend; the first channel at
  // twice its spend changes as its curve says, and the totals add up the channels.
  for (const c of got.periodCurves.same.channels) assert.equal(c.change.q50, 0);
  assert.equal(got.periodCurves.same.total.q50, 0);
  const tried = got.periodCurves.trial;
  const first = tried.channels.find((c) => c.channel === 0);
  const curve = got.periodCurves.busy.find((c) => c.channel === 0);
  assert.ok(Math.abs(first.curve.mean - curve.curve[2].mean) <= 1e-9 * Math.abs(curve.curve[2].mean));
  assert.ok(Math.abs(tried.total.mean - tried.channels.reduce((a, c) => a + c.change.mean, 0)) <= 1e-9 * Math.abs(tried.total.mean));
  assert.ok(Math.abs(tried.spend - tried.channels.reduce((a, c) => a + c.spend, 0)) <= 1e-9 * tried.spend);
  assert.ok(Math.abs(tried.tried - tried.channels.reduce((a, c) => a + c.multiplier * c.spend, 0)) <= 1e-9 * tried.tried);
  assert.equal(first.label, got.results.channels[0].reliability.label);
  assert.equal(got.periodCurves.refused, "EngineError");
  // Every result carries its label.
  for (const c of got.results.channels) assert.ok(["high", "medium", "low"].includes(c.reliability.label));
  // Progress only grows and ends with every chain done.
  const total = SETTINGS.warmup + SETTINGS.draws;
  got.progress.forEach((p, i) => {
    assert.equal(p.total, total);
    if (i > 0) p.done.forEach((n, c) => assert.ok(n >= got.progress[i - 1].done[c]));
  });
  assert.deepEqual(got.progress.at(-1).done, new Array(SETTINGS.chains).fill(total));
  console.log(`weekly_3ch.csv to the results, reallocations, forecasts, next moves, fit, holdout and result files in ${browserName}: identical to Node (${got.chains.length} chains, ${got.progress.length} progress reports)`);

  const cancelled = await page.evaluate(([bytes, settings]) => window.cancelRun(bytes, settings), [Array.from(csv), { ...SETTINGS, warmup: 1000, draws: 2000 }]);
  assert.equal(cancelled.outcome, "cancelled");
  console.log("a run cancelled after its first progress rejects with CancelledError");

  const refused = await page.evaluate((bytes) => window.refusals(bytes), Array.from(csv));
  assert.deepEqual(refused.csv, { name: "EngineError", code: "csv", detail: { kind: "unclosed_quote", line: 2 } });
  assert.equal(refused.prepare.code, "prepare");
  assert.equal(refused.prepare.detail.kind, "no_kpi");
  assert.deepEqual(refused.model, { name: "EngineError", code: "scale" });
  assert.equal(refused.holdout, null);
  assert.deepEqual(refused.dropped, { name: "EngineError", code: "input" });
  assert.equal(refused.tooLarge, true);
  assert.ok(refused.split.names.length >= 2);
  assert.ok(refused.split.series.every((n) => n === refused.split.days));
  console.log("refusals reach the page as EngineError with their code and detail");

  // A model of days: a daily event trial prepared, and its event evaluated with its check windows.
  const trial = JSON.parse(readFileSync(join(root, "bench/fixtures/synthetic/event_base_large_0.json"), "utf8"));
  const evaluated = await page.evaluate(([t, settings]) => window.evaluateEvent(t, settings), [trial, { seed: 5, sampler: { chains: 2, warmup: 60, draws: 40 } }]);
  assert.equal(evaluated.period, "day");
  assert.equal(evaluated.firstWeekday, (trial.days[0] + 3) % 7);
  const ev = evaluated.found;
  assert.equal(ev.daysFitted, trial.event.start);
  assert.deepEqual(evaluated.refused, new Array(9).fill("RangeError"));
  const paceDays = trial.spend.slice(trial.event.start - 56, trial.event.start);
  const pace = paceDays.reduce((x, y) => x + y, 0) / paceDays.length;
  assert.ok(Math.abs(ev.pace[0] / pace - 1) < 1e-9, `pace ${ev.pace[0]} vs ${pace}`);
  assert.equal(ev.checks.length, 4);
  assert.ok(["high", "medium", "low"].includes(ev.label));
  assert.deepEqual([ev.event.first, ev.event.days, ev.after.first, ev.after.days], [0, trial.event.length, trial.event.length, 7]);
  assert.ok(ev.event.multiplier.q05 < ev.event.multiplier.q95);
  assert.ok(Math.abs(ev.event.multiplier.q50 / trial.event.truth - 1) < 0.3, `${ev.event.multiplier.q50} vs ${trial.event.truth}`);
  assert.deepEqual([ev.kpiLikeControls, ev.flags.includes("kpi_like_control")], [[], false]);
  // The event's own period is 0 in its baseline, which is the one found without declaring it;
  // against the earlier occurrence (a rise of 0.8) the event is read lower.
  assert.equal(ev.againstEarlier, null);
  const own = evaluated.own;
  assert.ok(Math.abs(own.event.multiplier.q50 / ev.event.multiplier.q50 - 1) < 0.02, `${own.event.multiplier.q50} vs ${ev.event.multiplier.q50}`);
  assert.ok(own.againstEarlier.multiplier.q50 < 0.8 * own.event.multiplier.q50, `${own.againstEarlier.multiplier.q50} vs ${own.event.multiplier.q50}`);
  assert.deepEqual([own.againstEarlier.first, own.againstEarlier.days, own.againstEarlier.actual], [0, trial.event.length, own.event.actual]);
  assert.equal(own.after, null);
  // Of two columns, the one that follows the KPI moved with the event: at its usual level the
  // multiplier is higher, and nearer the one without the column.
  const { moved } = evaluated;
  assert.deepEqual([ev.movedControls, moved.movedControls.map((m) => m.control), moved.kpiLikeControls], [[], [moved.follows], []]);
  assert.ok(Math.abs(moved.movedControls[0].usual / moved.usual - 1) < 1e-9);
  assert.ok(moved.event.multiplier.q50 < 0.95 * moved.movedControls[0].multiplier.q50, `${moved.event.multiplier.q50} vs ${moved.movedControls[0].multiplier.q50}`);
  assert.ok(Math.abs(moved.movedControls[0].multiplier.q50 / ev.event.multiplier.q50 - 1) < 0.1, `${moved.movedControls[0].multiplier.q50} vs ${ev.event.multiplier.q50}`);
  // The last two days: each channel at its own pace, one with nothing before the day left out; a
  // period with no earlier occurrence has nothing to be read against; the KPI as a control is low.
  const edge = evaluated.edge;
  assert.equal(edge.pace.length, 3);
  assert.ok(Math.abs(edge.pace[2] / edge.reachPace - 1) < 1e-9, `${edge.pace[2]} vs ${edge.reachPace}`);
  assert.equal(edge.pace[1], null);
  assert.deepEqual(edge.frequency, [null, [3, 3]]);
  assert.deepEqual([edge.event.days, edge.after.first, edge.after.days, edge.againstEarlier], [1, 1, 1, null]);
  assert.deepEqual([edge.label, edge.kpiLikeControls, edge.flags.includes("kpi_like_control")], ["low", [edge.kpiControl], true]);
  console.log(`a daily event evaluated: ${ev.event.multiplier.q50.toFixed(2)} (truth ${trial.event.truth.toFixed(2)}), label ${ev.label}, ${ev.checks.length} check windows`);

  // Storage: a run kept, the page reloaded, the run read back with nothing computed again.
  const kept = await page.evaluate(([bytes, settings]) => window.storeRun(bytes, settings), [Array.from(csv), SETTINGS]);
  await page.reload();
  await page.waitForFunction(() => document.title === "ready");
  const back = await page.evaluate(([projectId, runId]) => window.reopen(projectId, runId), [kept.projectId, kept.runId]);
  assert.deepEqual(back.projects, [{ id: kept.projectId, name: "weekly_3ch", sources: [{ id: "0", name: "weekly_3ch.csv", encoding: "utf-8" }], state: { roles: ["kpi"] } }]);
  assert.deepEqual(back.runs, [{ id: kept.runId, current: true, sampler: SETTINGS }]);
  assert.deepEqual(back.results, kept.results);
  assert.deepEqual(back.results, want.results);
  assert.deepEqual(back.chains, kept.chains);
  assert.deepEqual(back.source, Array.from(csv));
  assert.equal(back.wasmFetches, 0, "the engine was loaded to read a stored run");
  assert.deepEqual(back.reallocation, kept.reallocation);
  console.log("a stored run reads back after a reload without the engine, and plans from its draws as before");
  assert.equal(back.afterRemove, 0);
  assert.deepEqual(back.imported, { name: "weekly_3ch", sameId: false });
  assert.deepEqual(back.importedResults, kept.results);
  assert.deepEqual(back.importedChains, kept.chains);
  assert.ok(back.reexported);
  assert.deepEqual(back.refused, ["FormatError", "FormatError", "FormatError"]);
  assert.equal(back.afterRefusals, 1);
  assert.deepEqual(back.staleRuns, [false]);
  assert.equal(back.renamed, "renamed");
  assert.deepEqual(back.renamedBack, { roles: [] });
  assert.equal(back.sourcesAfterRemove, 0);
  assert.deepEqual(back.listedWithBroken, [kept.runId]);
  assert.equal(back.chainMismatch, true);
  assert.deepEqual(back.afterRemoveRun, [kept.runId]);
  assert.deepEqual(back.badIds, ["TypeError", "TypeError", "TypeError", "TypeError"]);
  assert.equal(back.persistence, "boolean");
  console.log("a project exported, deleted and imported is the same; damaged files are refused whole; a changed table marks its runs");

  const templates = await page.evaluate((bytes) => window.templates(bytes), Array.from(csv));
  assert.deepEqual(templates.empty, []);
  assert.deepEqual(templates.saved, [
    { key: "b", value: { spend: "費用" } },
    { key: "a", value: [1, 2] },
  ]);
  assert.deepEqual(templates.reopened, ["b", "c", "d", "e"]);
  assert.equal(templates.longKey, "RangeError");
  assert.equal(templates.projects, 1);
  assert.equal(templates.unchangedByProjects, true);
  assert.deepEqual(templates.damaged, [0, 0, 0]);
  assert.deepEqual(templates.afterDamage, [{ key: "after", value: true }]);
  assert.deepEqual(templates.missing, []);
  console.log("templates are kept across projects, untouched by a project's export, import and removal; a damaged file reads as none");

  // Under connect-src 'none', with the engine given as bytes: the same run, the same results.
  const strictPage = await context.newPage();
  strictPage.on("pageerror", (error) => violations.push(String(error)));
  await strictPage.goto(strict.origin + "/");
  await strictPage.waitForFunction(() => document.title === "ready");
  const wasm = Array.from(readFileSync(join(dist, "engine.wasm")));
  const offline = await strictPage.evaluate(([bytes, wasmBytes, settings]) => window.strictRun(bytes, wasmBytes, settings), [Array.from(csv), wasm, SETTINGS]);
  assert.deepEqual(offline.results, want.results);
  assert.equal(offline.fetchRefused, true);
  console.log("under connect-src 'none', with the engine given as bytes, the same results; a fetch is refused");

  assert.deepEqual(violations, []);
  const allowed = new Set([origin, strict.origin].flatMap((o) => Object.keys(FILES).map((path) => o + path)));
  const outside = requests.filter((r) => r.method !== "GET" || !allowed.has(r.url));
  assert.deepEqual(outside, [], "a request other than the page's own files");
  console.log(`${requests.length} requests, all GETs of the page's own files`);
} catch (error) {
  failed = true;
  console.error(error);
} finally {
  await (browser ?? context).close();
  if (profile) rmSync(profile, { recursive: true, force: true });
  server.close();
  strict.server.close();
}
process.exit(failed ? 1 : 0);
