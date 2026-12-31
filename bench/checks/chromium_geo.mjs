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

// The last `H` periods of `media` with social at 0 in every second geo.
const pausedSocial = (media, H) =>
  media.map((m, i) => (isRows(m) ? m.map((row, g) => row.slice(-H).map((x) => (NAMES[i] === "social" && g % 2 === 0 ? 0 : x))) : m.slice(-H)));

// The run of `model` through the exports, its draws left pooled.
function runInNode(e, model) {
  const chains = Array.from({ length: SETTINGS.chains }, (_, chain) => {
    engine.build(e, model);
    return engine.chain(e, { ...SETTINGS, chain });
  });
  engine.build(e, model);
  engine.pool(e, chains);
  return chains;
}

// The steps of the page through the exports, from the dataset the model's own tests read.
function inNode(e, d, spans, season) {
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
  engine.build(e, model);
  const mode = Array.from(engine.quick(e));
  const atMode = engine.summarise(e, [{ draws: Float64Array.from(mode), divergent: 0 }], [1], T, C);
  const chains = runInNode(e, model);
  const results = engine.summarise(e, [], SETTINGS.multipliers, T, C);
  results.channels = named(results.channels);
  results.layers = engine.layers(e, new Array(C).fill(-1), C);
  const labels = results.channels.map((c) => c.reliability.label);
  const lower = (a, b) => ["low", "medium", "high"].find((label) => label === a || label === b);
  const geosOver = (span) =>
    engine.geoResults(e, d.geos.length, C, span).map(({ own, ...geo }) => ({ ...geo, mediators: own, channels: geo.channels.map(({ cap, ...c }, i) => ({ ...c, label: lower(labels[i], cap) })) }));
  const periods = [10, 11, 12, 60];
  const H = 4;
  const trial = engine.periodTrial(e, periods, [2, 1, 1]);
  const reallocation = engine.reallocate(e, C);
  const found = {
    quick: { mode, channels: atMode.channels.map((c, i) => ({ name: NAMES[i], contribution: c.contribution.mean, roi: c.roi.mean, share: c.share.mean })) },
    chains: chains.map((c) => ({ draws: Array.from(c.draws), divergent: c.divergent, step: c.step })),
    results,
    spans: engine.spans(e, C, spans).map(({ own, ...s }) => ({ ...s, mediators: own, channels: s.channels.map((c, i) => ({ ...c, label: labels[i] })) })),
    geoResults: [geosOver({ first: 0, periods: T }), geosOver(season)],
    curves: engine.periodCurves(e, periods, [0, 1, 2]).map((c) => ({ ...c, label: labels[c.channel] })),
    trial: { ...trial, channels: trial.channels.map((c) => ({ ...c, label: labels[c.channel] })) },
    reallocation: { ...reallocation, channels: named(reallocation.channels) },
    forecast: engine.forecast(e, K, C, { horizon: H, controls: [null, new Array(H).fill(0)], media: d.media.map((m) => nationalOf(m).slice(-H)), noiseSeed: 7 }),
    nextMoves: [engine.nextMove(e, K, C, { horizon: H, controls: [null, new Array(H).fill(0)], media: pausedSocial(d.media, H), seed: 0 }, 0, d.media.map((m) => engine.rowsOf(m).length))],
    fits: [engine.fit(e, T)],
  };
  // The holdout: the earlier periods of every geo with the baseline of the whole, then what
  // happened in each geo.
  const h = engine.holdoutLength(e, new Array(T).fill(true));
  const head = (series) => (isRows(series) ? series.map((row) => row.slice(0, T - h)) : series.slice(0, T - h));
  const early = {
    ...model,
    config: engine.configOf(e, model, T),
    kpi: head(d.kpi),
    controls: d.controls.map(head),
    channels: model.channels.map((c) => ({ ...c, spend: head(c.spend), media: head(c.media) })),
  };
  runInNode(e, early);
  const tail = (series) => (isRows(series) ? series.map((row) => row.slice(T - h)) : series.slice(T - h));
  const fitted = engine.heldOut(e, { kpi: tail(d.kpi), controls: d.controls.map(tail), channels: d.media.map((m) => ({ media: tail(m) })) });
  found.fits.push({ fitted, metrics: engine.fitMetrics(e, nationalOf(d.kpi).slice(T - h), fitted) });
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
  assert.deepEqual([table.geos, table.population, got.ignoredPopulation, got.absentGeos], [d.geos, d.population, [], []]);
  assert.deepEqual([table.period, table.periodsPerYear, got.T], ["week", WEEKS_PER_YEAR, d.kpi[0].length]);
  assert.deepEqual([table.kpi, table.channels.map((c) => c.media), table.controls.map((c) => c.values)], [d.kpi, d.media, d.controls]);
  assert.deepEqual(table.controls.map((c) => c.mean), [true, false]);

  const want = inNode(e, d, got.spans, got.season);
  for (const key of Object.keys(want)) assert.deepEqual(got[key], want[key], key);

  // The geos of a run add up to the country in the mean over the draws, and none has a high label.
  got.results.channels.forEach((c, i) => {
    const sum = got.geoResults[0].reduce((a, geo) => a + geo.channels[i].contribution.mean, 0);
    assert.ok(Math.abs(sum - c.contribution.mean) <= 1e-9 * c.contribution.mean);
    for (const geo of got.geoResults.flat()) assert.ok(geo.channels[i].label !== "high" && Number.isNaN(geo.channels[i].roi.mean) === (NAMES[i] === "tv"));
  });

  // A channel without a series per geo says so in the table, and in no label.
  assert.deepEqual(table.channels.map((c) => c.flags), [[], [], ["national_only"]]);
  for (const c of got.results.channels) assert.ok(["high", "medium", "low"].includes(c.reliability.label) && !c.reliability.flags.includes("national_only"));
  assert.deepEqual(got.layers.media.map((m) => [m.name, m.group]), [["search", 0], ["social", 0], ["tv", 1]]);
  assert.equal(got.layers.groups.length, 2);

  // The mapping of geos, the country, and rows split by a column and by geo.
  assert.deepEqual([got.areas.geos, got.areas.population], [["東", "西"], [d.population[0] + d.population[1], d.population[2] + d.population[3] + d.population[4]]]);
  const close = (a, b) => Math.abs(a - b) <= 1e-12 * Math.abs(b);
  sumRows(d.kpi.slice(0, 2)).forEach((v, t) => assert.ok(close(got.areas.kpi[0][t], v)));
  sumRows(d.kpi).forEach((v, t) => assert.ok(close(got.country.kpi[t], v)));
  assert.deepEqual([got.country.geo, got.country.quick], [[false, false], NAMES]);
  // A national spend beside media per geo: the spend of every period, and the geo without a row named.
  const { absentGeos, channel } = got.allocated;
  assert.deepEqual([absentGeos, channel.flags], [[{ source: "impressions", geos: ["geo_05"] }], []]);
  assert.deepEqual(channel.media, d.media[1].map((row, g) => (g === 4 ? row.map(() => 0) : row)));
  sumRows(channel.spend).forEach((v, t) => assert.ok(close(v, d.spend[2][t])));
  // The media before the KPI: from the table into the model, its holdout and its groups.
  const { late } = got;
  const weeks = (series, first, last) => (isRows(series) ? series.map((row) => row.slice(first, last)) : series.slice(first, last));
  assert.deepEqual(late.table.channels.map((c) => c.mediaHistory), d.media.map((m) => weeks(m, 0, 10)));
  assert.deepEqual(late.table.channels.map((c) => c.media), d.media.map((m) => weeks(m, 10)));
  const channels = NAMES.map((_, i) => ({ variable: "media", effect: "roi", spend: weeks(d.spend[i], 10), media: weeks(d.media[i], 10), frequency: null, mediaHistory: weeks(d.media[i], 0, 10) }));
  engine.build(e, { kpi: weeks(d.kpi, 10), population: d.population, controls: d.controls.map((c) => weeks(c, 10)), controlsPerCapita: [true, false], channels, periodsPerYear: WEEKS_PER_YEAR });
  assert.deepEqual(late.mode, Array.from(engine.quick(e)));
  assert.deepEqual(late.runs, [8, 8, 8]);
  assert.equal(late.perCapitaCountry.code, "national_per_capita");

  assert.deepEqual(got.split.names, ["A", "video"]);
  assert.deepEqual(got.split.series[0], { days: [20458, 20465], geos: { names: ["x", "y"], index: [0, 0] }, values: [1, 3] });

  const { refused } = got;
  assert.deepEqual([refused.nextMoves.name, refused.nextMoves.call], ["GeoModelError", "nextMoves"]);
  assert.equal(refused.countryPlan.name, "RangeError");
  assert.deepEqual([refused.evaluateEvent.name, refused.evaluateEvent.call], ["GeoModelError", "evaluateEvent"]);
  assert.equal(refused.plannedPerGeo.code, "plan");
  assert.deepEqual([refused.noPopulation.code, refused.noPopulation.detail.kind], ["prepare", "missing_population"]);
  assert.equal(refused.populationTwice.detail.kind, "bad_population");
  assert.deepEqual(refused.populationTwice.detail.geos, ["geo_01"]);
  assert.match(refused.modelWithoutPopulation.message, /population of each geo/);
  assert.match(refused.shortRow.message, /104 periods of the KPI in each of 5 geos/);
}
