// What the tests of the wasm-gc entry share: the engine as the workers load it, the engine called
// directly (bench/entry), the synthetic datasets as models of the glue, files read as CSV, and what
// compares with a golden.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { WEEKS_PER_YEAR, buildEntry, camelKeys, fixtureConfig, readDataset, readDescribed, readGeoDataset, readGolden, root } from "../../bench/lib/harness.mjs";
import { FLAGS } from "./codes.mjs";
import * as glue from "./engine.mjs";
import { Packer, Unpacker, instantiate, readBytes, readOutput, writeBytes, writeInput } from "./host.mjs";

export const benchEngine = (await WebAssembly.instantiate(buildEntry(), {})).instance.exports;
const wasm = readFileSync(join(root, "_build/wasm-gc/release/build/engine_worker/engine_worker.wasm"));
// An instance of the engine without a dataset.
export const freshEngine = () => instantiate(wasm);
export const engine = await freshEngine();

export const dataset = readDataset("weekly_3ch");
export const T = dataset.kpi.length;
export const C = dataset.spend.length;
export const zeros = new Array(T).fill(0);
// The baseline of weekly_3ch in its goldens, which the bench entry builds too.
export const FIXTURE = fixtureConfig(T, WEEKS_PER_YEAR);

// A dataset of the harness, national or of geos, as the glue takes it.
export const modelOf = (d, config) => ({
  kpi: d.kpi,
  population: d.population,
  controls: d.controls,
  channels: d.channels.map((c, i) => ({ ...c, spend: d.spend[i], media: d.media[i], frequency: d.frequency[i] })),
  periodsPerYear: WEEKS_PER_YEAR,
  config,
  kpiValue: d.kpi_value,
});

// Dataset `name` with a description of its channels and its config: that of channels.json, or
// else its spend as each channel's variable with the default priors and the baseline of the goldens.
// A golden's config without the prior keys was made with those of the datasets (MODEL.md "Defaults").
export function describedOf(name) {
  const description = readGolden("channels.json")[name];
  if (description) {
    const d = readDescribed(name, description);
    return { d, config: { ...fixtureConfig(d.kpi.length, WEEKS_PER_YEAR), ...camelKeys(description.config) } };
  }
  const d = readDataset(name);
  const n = d.kpi.length;
  const priors = glue.defaultPriors(engine, "media");
  return {
    d: {
      ...d,
      media: d.spend,
      frequency: d.spend.map(() => new Array(n).fill(0)),
      channels: d.spend.map(() => ({ variable: "media", effect: "roi", priors })),
      kpi_value: 1,
    },
    config: fixtureConfig(n, WEEKS_PER_YEAR),
  };
}

// Builds the model of a described dataset; returns the number of parameters.
export const buildDescribed = ({ d, config }) => glue.build(engine, modelOf(d, config));

const WEEKLY = modelOf(describedOf("weekly_3ch").d, FIXTURE);

// Builds the model of the first `n` periods of weekly_3ch with the baseline of the whole, which the
// holdout of fit.json keeps; returns the number of parameters.
export function build(n = T) {
  const head = (series) => series.slice(0, n);
  const channels = WEEKLY.channels.map((c) => ({ ...c, spend: head(c.spend), media: head(c.media), frequency: head(c.frequency) }));
  return glue.build(engine, { ...WEEKLY, kpi: head(WEEKLY.kpi), controls: WEEKLY.controls.map(head), channels });
}

// Builds the model of the first `n` periods and pools `draws` as one chain.
export function pool(draws, n = T) {
  build(n);
  writeInput(engine, draws.flat());
  assert.equal(engine.mmm_pool_chain(0), 1);
}

// Pools chains of draws of the effects, the other coordinates of the `n` parameters at 0:
// reliability reads the effects only. The divergent transitions are all in the first chain.
export function poolEffects(effectDraws, n, divergent = 0) {
  effectDraws.forEach((chain, c) => {
    writeInput(engine, chain.flatMap((effects) => [...effects, ...new Array(n - effects.length).fill(0)]));
    assert.equal(engine.mmm_pool_chain(c === 0 ? divergent : 0), c + 1);
  });
}

// geo_small as the glue takes it, with the baseline of its goldens.
export function geoSmall() {
  const d = readGeoDataset("geo_small", readGolden("geo.json").geo_small);
  return { d, model: modelOf(d, fixtureConfig(d.kpi[0].length, WEEKS_PER_YEAR)) };
}

// The name of the glue's field `key` in the goldens.
export const snake = (key) => key.replace(/[A-Z]/g, (c) => `_${c.toLowerCase()}`);

// A spec of prepare.json or prepare_geo.json, whose ranges are pairs, as the package takes it.
export const specOf = (spec) => ({ ...camelKeys(spec), intervals: spec.intervals.map((i) => ({ ...i, ranges: i.ranges.map(([first, last]) => ({ first, last })) })) });

// Flags as the engine gives them: each once, in the order of their bits.
export const inOrder = (flags) => FLAGS.filter((flag) => flags.includes(flag));

export const within = (got, want, tolerance) =>
  want === null ? Number.isNaN(got) : Math.abs(got - want) <= tolerance * (want === 0 ? 1 : Math.abs(want));

export const closeSummary = (s, want, at, tolerance) =>
  ["mean", "q05", "q50", "q95"].every((q) => within(s[q], at(want[q]), tolerance));

// The series of the country: the sum over the geos in each period, or a national series itself.
export const nationalSeries = (series) =>
  typeof series[0] === "number" ? Array.from(series) : series[0].map((_, t) => series.reduce((sum, row) => sum + row[t], 0));

// A dataset of history.json as the glue takes it: its first weeks lose their KPI and their media
// comes before it, and the first control of geos is per capita.
export function withHistory(name) {
  const golden = readGolden("history.json")[name];
  const n = golden.weeks_before;
  const geo = golden.per_capita.length > 0;
  const d = geo ? readGeoDataset(name, readGolden(name === "geo_small" ? "geo.json" : "geo_results.json")[name]) : describedOf(name).d;
  const rows = (series, f) => (typeof series[0] === "number" ? f(series) : series.map(f));
  const kept = (series) => rows(series, (row) => Array.from(row).slice(n));
  const before = (series) => rows(series, (row) => Array.from(row).slice(0, n));
  return {
    golden,
    model: {
      kpi: kept(d.kpi),
      ...(geo ? { population: d.population, controlsPerCapita: golden.per_capita } : {}),
      controls: d.controls.map(kept),
      channels: d.channels.map((c, i) => ({
        ...c,
        spend: kept(d.spend[i]),
        media: kept(d.media[i]),
        frequency: kept(d.frequency[i]),
        mediaHistory: before(d.media[i]),
        frequencyHistory: before(d.frequency[i]),
      })),
      periodsPerYear: WEEKS_PER_YEAR,
      config: { ...fixtureConfig(d.kpi.length, WEEKS_PER_YEAR), ...camelKeys(golden.config) },
      kpiValue: d.kpi_value,
    },
  };
}

// Calls the export `name` with `args` after writing `input`, and returns its output.
export function call(e, name, input, ...args) {
  writeInput(e, input);
  return readOutput(e, e[name](...args));
}

export const encode = (s) => new TextEncoder().encode(s);

// Reads `textOf` as CSV; returns the six numbers of mmm_read_csv, or throws on a refusal.
export function readCsv(textOf, delimiter = 0) {
  writeBytes(engine, encode(textOf));
  return readOutput(engine, engine.mmm_read_csv(delimiter));
}

export function csvRows(first, count) {
  const u = new Unpacker(readBytes(engine, engine.mmm_csv_rows(first, count)));
  const rows = u.list((r) => r.list((c) => c.string()));
  assert.ok(u.atEnd);
  return rows;
}

// A CSV cell for `s`, quoted.
export const quoted = (s) => `"${s.replaceAll('"', '""')}"`;

// The packed input of mmm_split: the days, the values and the groups.
export const splitInput = (days, values, groups = []) => {
  const p = new Packer().i32s(days).f64s(values.map((v) => v ?? NaN)).i32(groups.length);
  for (const [value, channel] of groups) p.string(value).string(channel);
  return p.bytes();
};

const closeSeries = (got, want) =>
  got.length === want.length && got.every((v, i) => Math.abs(v - want[i]) <= 1e-12 * (want[i] === 0 ? 1 : Math.abs(want[i])));

// Checks a prepared table against the reference's: exact but for the series, within 1e-12.
export function assertTable(name, got, want) {
  assert.equal(got.period, want.period, name);
  assert.equal(got.periodsPerYear, want.periods_per_year);
  assert.deepEqual(got.starts, want.starts);
  // A period without a record of the KPI is NaN, and null in a golden.
  const known = (_, t) => got.recorded[t % got.starts.length];
  assert.deepEqual([got.recorded, got.gaps], [want.recorded, want.gaps.map(([first, last]) => ({ first, last }))], name);
  assert.ok(got.kpi.every((v, t) => Number.isNaN(v) === (want.kpi[t] === null)), `${name} kpi`);
  assert.ok(closeSeries(got.kpi.filter(known), want.kpi.filter(known)), `${name} kpi`);
  assert.equal(got.channels.length, want.channels.length);
  got.channels.forEach((ch, i) => {
    const w = want.channels[i];
    for (const key of ["name", "variable", "effect", "flags", "deliveryWithoutSpend", "spendWithoutDelivery"]) {
      assert.deepEqual(ch[key], w[snake(key)], `${name} ${w.name} ${key}`);
    }
    assert.ok(closeSeries(ch.spend, w.spend) && closeSeries(ch.media, w.media), `${name} ${w.name}`);
    assert.ok(closeSeries(ch.mediaHistory, w.media_history), `${name} ${w.name} media_history`);
    for (const key of ["frequency", "frequencyHistory"]) {
      const series = w[snake(key)];
      assert.ok(series === null ? ch[key] === null : closeSeries(ch[key], series), `${name} ${w.name} ${key}`);
    }
  });
  assert.deepEqual(got.controls.map((c) => c.name), want.controls.map((c) => c.name));
  got.controls.forEach((ctl, j) => assert.ok(closeSeries(ctl.values, want.controls[j].values), `${name} ${ctl.name}`));
  assert.deepEqual(got.mediators.map((m) => [m.name, m.movedBy]), want.mediators.map((m) => [m.name, m.moved_by]), name);
  got.mediators.forEach((m, j) => {
    for (const key of ["values", "history"]) assert.ok(closeSeries(m[key], want.mediators[j][key]), `${name} ${m.name} ${key}`);
  });
  assert.deepEqual(got.leftOut, want.left_out);
  assert.deepEqual(Object.fromEntries(got.droppedDays.map((d) => [d.source, d.days])), want.dropped_days);
  assert.deepEqual(got.spread, want.spread);
  assert.deepEqual(got.overlapDays, want.overlap_days);
}
