// The part of chromium.mjs on a geo model: geo_small from its three files to the results of the
// country through the package, against the engine's exports in Node given the dataset, bit for bit.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import * as engine from "../../engine_worker/js/engine.mjs";
import { WEEKS_PER_YEAR, readGeoDataset, readGolden, root } from "../lib/harness.mjs";

const SETTINGS = { seed: 20261222, chains: 2, warmup: 20, draws: 10, targetAccept: 0.9, multipliers: [0, 1, 2] };
const NAMES = ["search", "social", "tv"];
const bytesOf = (suffix) => Array.from(readFileSync(join(root, `bench/fixtures/synthetic/geo_small${suffix}.csv`)));
const sumRows = (rows) => rows[0].map((_, t) => rows.reduce((sum, row) => sum + row[t], 0));
const isRows = (series) => Array.isArray(series[0]);
const nationalOf = (series) => (isRows(series) ? sumRows(series) : series);

// The run of `model` through the exports, its draws left pooled.
function runInNode(e, model) {
  const chains = Array.from({ length: SETTINGS.chains }, (_, chain) => {
    engine.buildGeo(e, model);
    return engine.chain(e, { ...SETTINGS, chain });
  });
  engine.buildGeo(e, model);
  engine.pool(e, chains);
  return chains;
}

// The steps of the page through the exports, from the dataset the model's own tests read.
function inNode(e, d, spans) {
  const T = d.kpi[0].length;
  const C = NAMES.length;
  const K = d.controls.length;
  const model = {
    kpi: d.kpi,
    population: d.population,
    controls: d.controls,
    channels: NAMES.map((_, i) => ({ variable: "media", effect: "roi", spend: d.spend[i], media: d.media[i], frequency: null })),
    periodsPerYear: WEEKS_PER_YEAR,
  };
  const named = (channels) => channels.map((c, i) => ({ name: NAMES[i], ...c }));
  engine.buildGeo(e, model);
  const mode = Array.from(engine.quick(e));
  const atMode = engine.summarise(e, [{ draws: Float64Array.from(mode), divergent: 0 }], [1], T, C);
  const chains = runInNode(e, model);
  const results = engine.summarise(e, [], SETTINGS.multipliers, T, C);
  results.channels = named(results.channels);
  results.layers = engine.layers(e, new Array(C).fill(-1), C);
  const labels = results.channels.map((c) => c.reliability.label);
  const periods = [10, 11, 12, 60];
  const H = 4;
  const trial = engine.periodTrial(e, periods, [2, 1, 1]);
  const reallocation = engine.reallocate(e, C);
  const found = {
    quick: { mode, channels: atMode.channels.map((c, i) => ({ name: NAMES[i], contribution: c.contribution.mean, roi: c.roi.mean, share: c.share.mean })) },
    chains: chains.map((c) => ({ draws: Array.from(c.draws), divergent: c.divergent, step: c.step })),
    results,
    spans: engine.spans(e, C, spans).map((s) => ({ ...s, channels: s.channels.map((c, i) => ({ ...c, label: labels[i] })) })),
    curves: engine.periodCurves(e, periods, [0, 1, 2]).map((c) => ({ ...c, label: labels[c.channel] })),
    trial: { ...trial, channels: trial.channels.map((c) => ({ ...c, label: labels[c.channel] })) },
    reallocation: { ...reallocation, channels: named(reallocation.channels) },
    forecast: engine.forecast(e, K, C, { horizon: H, controls: [null, new Array(H).fill(0)], media: d.media.map((m) => nationalOf(m).slice(-H)), noiseSeed: 7 }),
    fits: [engine.fit(e, T)],
  };
  // The holdout: the earlier periods of every geo with the baseline of the whole, then the country's
  // actual media and national controls as the plan.
  const h = engine.holdoutLength(e, T);
  const head = (series) => (isRows(series) ? series.map((row) => row.slice(0, T - h)) : series.slice(0, T - h));
  const early = {
    ...model,
    config: engine.defaultConfig(e, T, model.periodsPerYear),
    kpi: head(d.kpi),
    controls: d.controls.map(head),
    channels: model.channels.map((c) => ({ ...c, spend: head(c.spend), media: head(c.media) })),
  };
  runInNode(e, early);
  const tail = (series) => nationalOf(series).slice(T - h);
  const held = engine.forecast(e, K, C, { horizon: h, controls: d.controls.map((c) => (isRows(c) ? null : tail(c))), media: d.media.map(tail) });
  const fitted = Float64Array.from(held.expected, (s) => s.mean);
  found.fits.push({ fitted, metrics: engine.fitMetrics(e, tail(d.kpi), fitted) });
  found.fits = found.fits.map((f) => ({ fitted: Array.from(f.fitted), metrics: f.metrics }));
  found.holdout = { length: h, rows: early.kpi.map((row) => row.length) };
  return found;
}

/** Runs the page's `runGeo` and checks what it gives; `e` is the engine of the same wasm in Node. */
export async function checkGeo(page, e) {
  const files = { local: bytesOf(""), national: bytesOf("_national"), population: bytesOf("_population") };
  const got = await page.evaluate(([f, settings]) => window.runGeo(f, settings), [files, SETTINGS]);
  const d = readGeoDataset("geo_small", readGolden("geo.json").geo_small);
  const { table } = got;
  assert.deepEqual([table.geos, table.population, got.ignored_population], [d.geos, d.population, []]);
  assert.deepEqual([table.period, table.periods_per_year, got.T], ["week", WEEKS_PER_YEAR, d.kpi[0].length]);
  assert.deepEqual([table.kpi, table.channels.map((c) => c.media), table.controls.map((c) => c.values)], [d.kpi, d.media, d.controls]);

  const want = inNode(e, d, got.spans.map((s) => [s.first, s.periods]));
  for (const key of Object.keys(want)) assert.deepEqual(got[key], want[key], key);

  // A channel without a series per geo says so in the table, and in no label.
  assert.deepEqual(table.channels.map((c) => c.flags), [[], [], ["national_only"]]);
  for (const c of got.results.channels) assert.ok(["high", "medium", "low"].includes(c.reliability.label) && !c.reliability.flags.includes("national_only"));
  assert.deepEqual(got.layers.media.map((m) => [m.name, m.group]), [["search", 0], ["social", 0], ["tv", 1]]);
  assert.equal(got.layers.groups.length, 2);

  // The result files hold the country's results: no name, population or series of a geo.
  const numbersIn = (v) => (typeof v === "number" ? [v] : typeof v === "object" && v !== null ? Object.values(v).flatMap(numbersIn) : []);
  const ofGeos = new Set([...d.population, ...d.kpi.flat(), ...d.kpi.map((row) => row.reduce((a, b) => a + b, 0)), ...nationalOf(d.kpi)]);
  got.files.forEach((text) => {
    for (const geo of d.geos) assert.ok(!text.includes(geo), geo);
    for (const v of numbersIn(JSON.parse(text))) assert.ok(!ofGeos.has(v), `${v} is of a geo or the KPI`);
  });
  assert.equal(JSON.parse(got.files[0]).amounts, null);
  assert.equal(JSON.parse(got.files[0]).periods.count, got.T);

  // The mapping of geos, the country, and rows split by a column and by geo.
  assert.deepEqual([got.areas.geos, got.areas.population], [["東", "西"], [d.population[0] + d.population[1], d.population[2] + d.population[3] + d.population[4]]]);
  const close = (a, b) => Math.abs(a - b) <= 1e-12 * Math.abs(b);
  sumRows(d.kpi.slice(0, 2)).forEach((v, t) => assert.ok(close(got.areas.kpi[0][t], v)));
  sumRows(d.kpi).forEach((v, t) => assert.ok(close(got.country.kpi[t], v)));
  assert.deepEqual([got.country.geo, got.country.quick], [[false, false], NAMES]);
  assert.deepEqual(got.split.names, ["A", "video"]);
  assert.deepEqual(got.split.series[0], { days: [20458, 20465], geos: { names: ["x", "y"], index: [0, 0] }, values: [1, 3] });

  const { refused } = got;
  assert.deepEqual([refused.nextMoves.name, refused.nextMoves.call], ["GeoModelError", "nextMoves"]);
  assert.deepEqual([refused.evaluateEvent.name, refused.evaluateEvent.call], ["GeoModelError", "evaluateEvent"]);
  assert.equal(refused.plannedPerGeo.code, "plan");
  assert.deepEqual([refused.noPopulation.code, refused.noPopulation.detail.kind], ["prepare", "missing_population"]);
  assert.equal(refused.populationTwice.detail.kind, "bad_population");
  assert.deepEqual(refused.populationTwice.detail.geos, ["geo_01"]);
  assert.match(refused.modelWithoutPopulation.message, /population of each geo/);
  assert.match(refused.shortRow.message, /5 rows of 104 values/);
}
