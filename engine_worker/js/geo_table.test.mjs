// The preparation of a table of geos through the wasm-gc entry: the cases of prepare_geo.json, with
// the bounds of the MoonBit tests (docs/dev/COMMANDS.md "MoonBit").
//   node --test engine_worker/js/geo_table.test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { test } from "node:test";
import { WEEKS_PER_YEAR, fixtureConfig, readGeoDataset, readGolden, root } from "../../bench/lib/harness.mjs";
import { ERRORS } from "./codes.mjs";
import { build, quick } from "./engine.mjs";
import { readOutput, writeBytes, writeInput } from "./host.mjs";
import { packGeoSpec, packSpec, prepareGeo, readGeos, splitGeos } from "./table.mjs";
import { assertTable, csvRows, engine, quoted, readCsv, specOf, splitInput } from "./testing.mjs";

const { input: ERROR_INPUT } = ERRORS;
const geoGolden = readGolden("prepare_geo.json");

// The geo of each row of a source of prepare_geo.json as readGeos gives it.
function geoColumn(cells) {
  const names = [...new Set(cells)];
  const at = new Map(names.map((name, i) => [name, i]));
  return { names, index: cells.map((cell) => at.get(cell)) };
}

const geoSpec = (spec) => ({ ...specOf(spec), sources: spec.sources.map((s) => ({ ...s, geos: s.geos ? geoColumn(s.geos) : null })) });

// A series of a geo table in layout order, whatever its rows.
const flat = (series) => series?.flat() ?? null;

test("the tables of prepare_geo.json are made as there, series within 1e-12", () => {
  for (const [name, { spec, table: want }] of Object.entries(geoGolden.tables)) {
    const { table, ...head } = prepareGeo(engine, geoSpec(spec));
    assert.deepEqual(head, { geos: want.geos, population: want.population, ignoredPopulation: want.ignored_population, ignoredPopulationCount: want.ignored_population_count, absentGeos: want.absent_geos }, name);
    const G = want.geos.length;
    if (G > 0) {
      const T = table.starts.length;
      assert.deepEqual(table.kpi.map((row) => row.length), new Array(G).fill(T));
      // The project's controls come first, then the declared periods, which are no means.
      assert.deepEqual(table.controls.map((c) => c.mean), table.controls.map((_, k) => spec.controls[k]?.mean ?? false), name);
      // A national channel is one series, any other a row per geo.
      for (const c of table.channels) assert.equal(c.spend.length, c.flags.includes("national_only") ? T : G, c.name);
      // So is its media before the KPI, as long in every geo and for every channel.
      const before = (c) => (c.flags.includes("national_only") ? [c.mediaHistory] : c.mediaHistory).map((row) => row.length);
      assert.ok(new Set(table.channels.flatMap(before)).size <= 1, name);
      assert.deepEqual(table.channels.flatMap((c, i) => (c.flags.includes("national_only") ? [i] : [])), want.national_only);
    }
    const channels = table.channels.map((c) => ({
      ...c,
      spend: flat(c.spend),
      media: flat(c.media),
      mediaHistory: flat(c.mediaHistory),
      frequency: flat(c.frequency),
      frequencyHistory: flat(c.frequencyHistory),
      flags: c.flags.filter((f) => f !== "national_only"),
    }));
    const controls = table.controls.map((c) => ({ ...c, values: flat(c.values) }));
    const mediators = table.mediators.map((m) => ({ ...m, values: flat(m.values), history: flat(m.history) }));
    assertTable(name, { ...table, kpi: flat(table.kpi), channels, controls, mediators }, want.table);
  }
});

test("the refusals of prepare_geo.json: kind, source, days, count and geos as there", () => {
  for (const [name, c] of Object.entries(geoGolden.errors)) {
    const detail = { kind: c.error, source: c.source, count: c.count, days: c.days, ...(c.geos.length > 0 && { geos: c.geos }) };
    assert.throws(() => prepareGeo(engine, geoSpec(c.spec)), (e) => {
      assert.equal(e.code, "prepare", name);
      assert.deepEqual(e.detail, detail, name);
      return true;
    });
  }
});

test("a source whose geos are not places in its names is refused before it is packed", () => {
  const spec = geoSpec(geoGolden.tables.regions.spec);
  const [source, ...rest] = spec.sources;
  for (const bad of [-1, 0.5, NaN, null, "0", 2 ** 31]) {
    const index = [...source.geos.index];
    index[2] = bad;
    const changed = { ...spec, sources: [{ ...source, geos: { ...source.geos, index } }, ...rest] };
    assert.throws(() => prepareGeo(engine, changed), (e) => e instanceof TypeError && e.message.includes(`"${source.name}": the geo of row 3 is`));
  }
});

test("a geo column is listed and split as in prepare_geo.json", () => {
  const throwsKind = (call, kind) => assert.throws(call, (e) => e.code === "prepare" && e.detail.kind === kind);
  for (const c of geoGolden.lists.filter((c) => c.cells.length > 0)) {
    readCsv(["geo", ...c.cells.map(quoted)].join("\n"));
    if (c.error) throwsKind(() => readGeos(engine, 0), c.error);
    else assert.deepEqual(readGeos(engine, 0), { names: c.names, index: c.index });
  }
  for (const c of geoGolden.splits) {
    readCsv(["key,geo", ...c.keys.map((key, i) => `${quoted(key)},${quoted(c.geos[i])}`)].join("\n"));
    const split = () => splitGeos(engine, 0, 1, c.days, c.values, c.groups);
    if (c.error) {
      throwsKind(split, c.error);
      continue;
    }
    const got = split();
    assert.deepEqual(got.names, c.names);
    got.series.forEach((s, i) => {
      assert.deepEqual(s.geos, { names: c.geo_names, index: c.parts[i].geos });
      assert.deepEqual([s.days, s.values], [c.parts[i].days, c.parts[i].values.map((v) => v ?? NaN)]);
    });
  }
});

test("a geo column or a packed geo project that is malformed is refused as input", () => {
  readCsv("k,g\nx,a\ny,b\n");
  assert.ok(engine.mmm_read_geos(1) > 0);
  for (const column of [-1, 2]) assert.equal(engine.mmm_read_geos(column), ERROR_INPUT);
  const rows = splitInput([0, 7], [1, 2]);
  const splitCode = (bytes, ...columns) => {
    writeBytes(engine, bytes);
    return engine.mmm_split_geos(...columns);
  };
  assert.ok(splitCode(rows, 0, 1) > 0);
  for (const columns of [[-1, 1], [2, 1], [0, -1], [0, 2]]) assert.equal(splitCode(rows, ...columns), ERROR_INPUT);
  assert.equal(splitCode(splitInput([0], [1]), 0, 1), ERROR_INPUT);
  assert.equal(splitCode(Uint8Array.from([...rows, 0]), 0, 1), ERROR_INPUT);
  engine.mmm_drop_csv();
  assert.equal(engine.mmm_read_geos(0), ERROR_INPUT);
  assert.equal(splitCode(rows, 0, 1), ERROR_INPUT);

  const spec = geoSpec(geoGolden.tables.regions.spec);
  const prepareCode = (bytes) => {
    writeBytes(engine, bytes);
    return engine.mmm_prepare_geo();
  };
  const bytes = packGeoSpec(spec);
  assert.ok(prepareCode(bytes) > 0);
  assert.equal(prepareCode(bytes.slice(0, -1)), ERROR_INPUT);
  assert.equal(prepareCode(Uint8Array.from([...bytes, 0])), ERROR_INPUT);
  // The project of mmm_prepare alone, without what follows it here.
  assert.equal(prepareCode(packSpec(spec)), ERROR_INPUT);
  // The place of the first row of the first source: after the project, a flag, the names and a count.
  const { names, index } = spec.sources[0].geos;
  const at = packSpec(spec).length + 1 + 4 + names.reduce((sum, name) => sum + 4 + new TextEncoder().encode(name).length, 0) + 4;
  const view = new DataView(bytes.buffer, bytes.byteOffset);
  assert.equal(view.getInt32(at, true), index[0]);
  for (const place of [-1, 3]) {
    view.setInt32(at, place, true);
    assert.equal(prepareCode(bytes), ERROR_INPUT);
  }
});

test("the largest geo model a table gives is the largest the model takes", () => {
  const monday = Date.UTC(2026, 2, 2) / 86400000;
  const prepared = (G) => {
    const names = Array.from({ length: G }, (_, g) => `geo ${g}`);
    const at = Array.from({ length: 8 * G }, (_, i) => [Math.floor(i / G), i % G]);
    const sales = { name: "sales", role: "kpi", granularity: "week", days: at.map(([t]) => monday + 7 * t), values: at.map(([t, g]) => 10 + t * (g + 1)), geos: { names, index: at.map(([, g]) => g) } };
    return prepareGeo(engine, { sources: [sales], channels: [], controls: [], intervals: [], population: { geos: names, values: names.map(() => 1) }, groups: [], country: false });
  };
  const G = geoGolden.max_geos;
  const { table } = prepared(G);
  writeInput(engine, table.kpi.flat());
  assert.equal(engine.mmm_set_kpi(G), 8);
  assert.throws(() => prepared(G + 1), (e) => e.detail.kind === "too_many_geos");
  writeInput(engine, new Array(8 * (G + 1)).fill(1));
  assert.equal(engine.mmm_set_kpi(G + 1), ERROR_INPUT);
});

test("the files of geo_small through the entry alone: read, prepared and modelled as the dataset of the model tests is", () => {
  // Reads a file of the dataset and gives its columns by title, with the days when it has dates.
  const file = (suffix) => {
    readCsv(readFileSync(join(root, `bench/fixtures/synthetic/geo_small${suffix}.csv`), "utf8"));
    const header = csvRows(0, 1)[0];
    const numbers = (title) => {
      const out = readOutput(engine, engine.mmm_read_numbers(header.indexOf(title)));
      const n = out[0];
      assert.equal(out[1 + n], 0, `no bad cell in ${title}`);
      return Array.from(out.slice(1, 1 + n));
    };
    const dates = readOutput(engine, engine.mmm_read_dates(0));
    const n = dates[0];
    const geoAt = header.indexOf("geo");
    return { header, numbers, days: Array.from(dates.slice(1 + n, 1 + 2 * n)), granularity: dates.at(-1), geos: geoAt < 0 ? null : readGeos(engine, geoAt) };
  };
  const sourcesOf = (suffix, roles) => {
    const { numbers, days, granularity, geos } = file(suffix);
    assert.equal(granularity, 1, "weekly");
    return Object.entries(roles).map(([name, role]) => ({ name, role, granularity: "week", days, values: numbers(name), geos }));
  };
  const channel = (name) => ({ name, spend: [name], media: [], reach: null, frequency: null, kind: "other", outcome: false });
  const sources = [
    ...sourcesOf("", { kpi: "kpi", search: "spend", social: "spend", temperature: "control" }),
    ...sourcesOf("_national", { tv: "spend", holiday: "control" }),
  ];
  const people = file("_population");
  const { geos, population, ignoredPopulation, table } = prepareGeo(engine, {
    sources,
    channels: ["search", "social", "tv"].map(channel),
    controls: [
      { source: "temperature", mean: true, searchVolume: false },
      { source: "holiday", mean: false, searchVolume: false },
    ],
    intervals: [],
    population: { geos: people.geos.names, values: people.numbers("population") },
    groups: [],
    country: false,
  });
  const description = readGolden("geo.json").geo_small;
  const d = readGeoDataset("geo_small", description);
  assert.deepEqual([geos, population, ignoredPopulation], [d.geos, d.population, []]);
  assert.deepEqual(table.kpi, d.kpi);
  assert.deepEqual(table.channels.map((c) => c.spend), d.spend);
  assert.deepEqual(table.channels.map((c) => c.media), d.media);
  assert.deepEqual(table.controls.map((c) => c.values), d.controls);
  assert.deepEqual(table.channels.map((c) => c.flags), [[], [], ["national_only"]]);

  // The model of the prepared table, its flags with it, is the model of the dataset to the last bit.
  const T = table.starts.length;
  const model = (channels) => ({
    kpi: table.kpi,
    population,
    controls: table.controls.map((c) => c.values),
    channels: channels.map((c, i) => ({ ...c, priors: d.channels[i].priors })),
    periodsPerYear: table.periodsPerYear,
    config: fixtureConfig(T, WEEKS_PER_YEAR),
    kpiValue: d.kpi_value,
  });
  assert.equal(build(engine, model(table.channels)), description.n_params);
  const prepared = quick(engine);
  build(engine, model(d.channels.map((c, i) => ({ ...c, spend: d.spend[i], media: d.media[i], frequency: d.frequency[i] }))));
  assert.deepEqual(prepared, quick(engine));
  readGolden("quick_geo.json").geo_small.theta.forEach((v, i) => assert.ok(Math.abs(prepared[i] - v) <= 1e-2, `coordinate ${i}`));
});
