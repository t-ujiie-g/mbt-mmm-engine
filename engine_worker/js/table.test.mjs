// The data preparation through the wasm-gc entry: the cases of text.json, prepare.json and
// prepare_geo.json, with the bounds of the MoonBit tests (docs/dev/COMMANDS.md "MoonBit").
//   node --test engine_worker/js/table.test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { test } from "node:test";
import { WEEKS_PER_YEAR, buildEntry, fixtureConfig, hex, readDataset, readGeoDataset, readGolden, root } from "../../bench/lib/harness.mjs";
import { buildGeo, packGeoSpec, packSpec, prepareGeo, quick, readGeos, splitGeos, unpackPrepared } from "./engine.mjs";
import { MAX_INPUT_BYTES, Packer, Unpacker, instantiate, readBytes, readOutput, writeBytes, writeInput } from "./host.mjs";

const ERROR_INPUT = -1;
const ERROR_CSV = -8;
const ERROR_PREPARE = -9;

buildEntry();
const engine = await instantiate(readFileSync(join(root, "_build/wasm-gc/release/build/engine_worker/engine_worker.wasm")));
const text = readGolden("text.json");
const golden = readGolden("prepare.json");
const geoGolden = readGolden("prepare_geo.json");

const encode = (s) => new TextEncoder().encode(s);

// Reads `text` as CSV; returns the six numbers of mmm_read_csv, or throws on a refusal.
function readCsv(textOf, delimiter = 0) {
  writeBytes(engine, encode(textOf));
  return readOutput(engine, engine.mmm_read_csv(delimiter));
}

function csvRows(first, count) {
  const u = new Unpacker(readBytes(engine, engine.mmm_csv_rows(first, count)));
  const rows = u.list((r) => r.list((c) => c.string()));
  assert.ok(u.atEnd);
  return rows;
}

function errorDetail(read) {
  return read(new Unpacker(readBytes(engine, engine.mmm_error_detail())));
}

test("a packer grows past its first bytes and keeps what it has packed", () => {
  const values = Array.from({ length: 5000 }, (_, i) => i - 0.5);
  const u = new Unpacker(new Packer().u8(300).flag(true).i32(-7).string("地域").f64s(values).i32s([1, -2]).strings(["", "é"]).optionString(null).bytes());
  assert.deepEqual([u.u8(), u.flag(), u.i32(), u.string()], [44, true, -7, "地域"]);
  assert.deepEqual([u.f64s(), u.i32s(), u.strings(), u.flag()], [values, [1, -2], ["", "é"], false]);
  assert.ok(u.atEnd);
  assert.deepEqual([...new Packer().i32(258).string("é").bytes()], [2, 1, 0, 0, 2, 0, 0, 0, 0xc3, 0xa9]);
});

test("a packer refuses more than the engine's input limit, naming it", async () => {
  assert.equal(new Packer(2004).f64s(new Array(250).fill(1)).bytes().length, 2004);
  assert.throws(() => new Packer(2003).f64s(new Array(250).fill(1)), { name: "RangeError", message: /at most 2003 bytes/ });
  // The limit of the glue is the engine's.
  const fresh = await instantiate(readFileSync(join(root, "_build/wasm-gc/release/build/engine_worker/engine_worker.wasm")));
  assert.ok(fresh.mmm_input(MAX_INPUT_BYTES) > 0);
  assert.equal(fresh.mmm_input(MAX_INPUT_BYTES + 1), -1);
});

test("the CSV files of text.json read as there, refusals with their kind and line", () => {
  const defaults = text.limits;
  let ran = 0;
  for (const c of text.csv) {
    // Cases with smaller limits than the defaults are for the reader alone.
    if (Object.entries(c.limits).some(([k, v]) => v !== defaults[k])) continue;
    ran++;
    writeBytes(engine, encode(c.text));
    const delimiter = c.delimiter === null ? 0 : c.delimiter.codePointAt(0);
    const code = engine.mmm_read_csv(delimiter);
    if (c.error) {
      assert.equal(code, ERROR_CSV);
      const [kind, row] = errorDetail((u) => [u.string(), u.i32()]);
      assert.deepEqual({ kind, row }, c.error);
      assert.equal(engine.mmm_csv_rows(0, 1), ERROR_INPUT);
      continue;
    }
    const [d, rows, columns, skipped, padded, trimmed] = readOutput(engine, code);
    const t = c.table;
    assert.equal(String.fromCodePoint(d), t.delimiter);
    assert.deepEqual([rows, columns, skipped, padded, trimmed], [t.rows.length, t.rows[0].length, t.skipped_lines, t.padded_rows, t.trimmed_rows]);
    assert.deepEqual(csvRows(0, rows + 5), t.rows);
    assert.deepEqual(csvRows(1, 1), t.rows.slice(1, 2));
  }
  assert.ok(ran >= 40);
  writeBytes(engine, encode("a,b\n1,2\n"));
  assert.equal(engine.mmm_read_csv(0x7c), ERROR_INPUT);
  writeBytes(engine, Uint8Array.from([0x61, 0xff, 0x0a]));
  assert.equal(engine.mmm_read_csv(0), ERROR_INPUT);
  // Over the file limit, refused before the text is decoded: these bytes are not UTF-8.
  writeBytes(engine, new Uint8Array(50 * 1024 * 1024 + 1).fill(0xff));
  assert.equal(engine.mmm_read_csv(0), ERROR_CSV);
  assert.deepEqual(errorDetail((u) => [u.string(), u.i32()]), ["too_large", -1]);
});

test("the columns of text.json read as dates and numbers as there", () => {
  for (const c of text.columns) {
    readCsv(c.text);
    if (c.error) {
      assert.equal(engine.mmm_read_numbers(c.column), ERROR_INPUT);
      assert.equal(engine.mmm_read_dates(c.column), ERROR_INPUT);
      continue;
    }
    const numbers = readOutput(engine, engine.mmm_read_numbers(c.column));
    const n = numbers[0];
    assert.equal(n, c.numbers.bits.length);
    c.numbers.bits.forEach((bits, r) => {
      if (bits === null) assert.ok(Number.isNaN(numbers[1 + r]));
      else assert.equal(hex(numbers[1 + r]), bits);
    });
    const rest = Array.from(numbers.slice(1 + n));
    assert.deepEqual(rest, [c.numbers.bad_count, c.numbers.bad_rows.length, ...c.numbers.bad_rows]);
    const dates = readOutput(engine, engine.mmm_read_dates(c.column));
    assert.equal(dates[0], n);
    assert.deepEqual(Array.from(dates.slice(1, 1 + n)), c.dates.kinds.map((k) => (k === "month" ? 1 : 0)));
    assert.deepEqual(Array.from(dates.slice(1 + n, 1 + 2 * n)), c.dates.days);
    const tail = Array.from(dates.slice(1 + 2 * n));
    assert.deepEqual(tail.slice(0, -1), [c.dates.bad_count, c.dates.bad_rows.length, ...c.dates.bad_rows]);
    // A column of days and months is refused when its granularity is decided.
    const mixed = new Set(c.dates.kinds).size > 1;
    if (c.dates.bad_count > 0 || mixed) assert.equal(tail.at(-1), -1);
    else assert.ok([0, 1, 2].includes(tail.at(-1)));
  }
  engine.mmm_drop_csv();
  assert.equal(engine.mmm_read_numbers(0), ERROR_INPUT);
  assert.equal(engine.mmm_read_dates(0), ERROR_INPUT);
  assert.equal(engine.mmm_csv_rows(0, 1), ERROR_INPUT);
});

test("the granularity of a column of dates is that of prepare.json", () => {
  const names = ["day", "week", "month"];
  const iso = (day) => new Date(day * 86400000).toISOString().slice(0, 10);
  // A column of no dates is a file of no rows, which the reader refuses first.
  for (const g of golden.granularities.filter((g) => g.days.length > 0)) {
    const lines = g.days.map((day, i) => (g.kinds[i] === "month" ? iso(day).slice(0, 7) : iso(day)));
    readCsv(["date", ...lines].join("\n"));
    const out = readOutput(engine, engine.mmm_read_dates(0));
    const granularity = out.at(-1);
    if (g.error) assert.equal(granularity, -1);
    else assert.equal(names[granularity], g.granularity);
  }
});

// A CSV cell for `s`, quoted.
const quoted = (s) => `"${s.replaceAll('"', '""')}"`;

// The packed input of mmm_split: the days, the values and the groups.
const splitInput = (days, values, groups = []) => {
  const p = new Packer().i32s(days).f64s(values.map((v) => v ?? NaN)).i32(groups.length);
  for (const [value, channel] of groups) p.string(value).string(channel);
  return p.bytes();
};

test("the splits of prepare.json, by a column of the file read, with their groups", () => {
  for (const s of golden.splits) {
    readCsv(["key", ...s.keys.map(quoted)].join("\n"));
    writeBytes(engine, splitInput(s.days, s.values, s.groups));
    const code = engine.mmm_split(0);
    if (s.error) {
      assert.equal(code, ERROR_PREPARE);
      assert.equal(errorDetail((u) => u.string()), s.error);
      continue;
    }
    const u = new Unpacker(readBytes(engine, code));
    const names = u.list((r) => r.string());
    assert.deepEqual(names, s.names);
    assert.deepEqual(u.i32s(), s.sorted_days);
    for (const series of s.series) assert.deepEqual(u.f64s(), series);
    assert.ok(u.atEnd);
  }
  // The file read last has one data row.
  writeBytes(engine, splitInput([0], [0]));
  assert.ok(engine.mmm_split(0) > 0);
  writeBytes(engine, splitInput([0, 1], [0, 1]));
  assert.equal(engine.mmm_split(0), ERROR_INPUT);
  assert.equal(engine.mmm_split(5), ERROR_INPUT);
  writeBytes(engine, splitInput([0], [0], [["a", "b"]]).slice(0, -1));
  assert.equal(engine.mmm_split(0), ERROR_INPUT);
});

test("the lists of prepare.json, each value of a column with its total", () => {
  for (const s of golden.split_lists.filter((s) => s.keys.length > 0)) {
    readCsv(["key", ...s.keys.map(quoted)].join("\n"));
    writeBytes(engine, new Packer().f64s(s.values.map((v) => v ?? NaN)).bytes());
    const code = engine.mmm_split_values(0);
    if (s.error) {
      assert.equal(code, ERROR_PREPARE);
      assert.equal(errorDetail((u) => u.string()), s.error);
      continue;
    }
    const u = new Unpacker(readBytes(engine, code));
    assert.deepEqual(u.list((r) => r.string()), s.names);
    assert.deepEqual(u.f64s(), s.totals);
    assert.ok(u.atEnd);
  }
  writeBytes(engine, new Packer().f64s([1, 2, 3]).bytes());
  assert.equal(engine.mmm_split_values(0), ERROR_INPUT);
  assert.equal(engine.mmm_split_values(9), ERROR_INPUT);
});

test("rows are written from the first asked for up to the end, and a first row or count outside the file is refused", () => {
  const [rows] = readCsv("a,b\n1,2\n3,4\n").slice(1);
  assert.equal(rows, 3);
  assert.deepEqual(csvRows(1, rows), [["1", "2"], ["3", "4"]]);
  assert.deepEqual(csvRows(2, 1), [["3", "4"]]);
  assert.deepEqual(csvRows(0, 0), []);
  assert.equal(engine.mmm_csv_rows(rows, 1), ERROR_INPUT);
  assert.equal(engine.mmm_csv_rows(0, -1), ERROR_INPUT);
  assert.equal(engine.mmm_csv_rows(-1, 1), ERROR_INPUT);
});

test("a column with one cell that is not a date has no granularity, even when the rest are weeks", () => {
  // The cell that is not a date reads as day 0, which the other days follow by a week each.
  readCsv("date\nx\n1970-01-08\n1970-01-15\n1970-01-22\n");
  const out = readOutput(engine, engine.mmm_read_dates(0));
  assert.deepEqual(Array.from(out.slice(5, 9)), [0, 7, 14, 21]);
  assert.deepEqual(Array.from(out.slice(9)), [1, 1, 1, -1]);
  readCsv("date\n1970-01-01\n1970-01-08\n1970-01-15\n1970-01-22\n");
  assert.equal(readOutput(engine, engine.mmm_read_dates(0)).at(-1), 1);
});

test("a split by the last column is read, one past it is refused, and a group of empty strings is read whole", () => {
  readCsv("v,k\n1,x\n2,y\n");
  const input = (groups = []) => splitInput([0, 7], [1, 2], groups);
  writeBytes(engine, input());
  assert.ok(engine.mmm_split(1) > 0);
  writeBytes(engine, input());
  assert.equal(engine.mmm_split(2), ERROR_INPUT);
  writeBytes(engine, new Packer().f64s([1, 2]).bytes());
  assert.ok(engine.mmm_split_values(1) > 0);
  writeBytes(engine, new Packer().f64s([1, 2]).bytes());
  assert.equal(engine.mmm_split_values(2), ERROR_INPUT);
  // Two empty strings, 8 bytes, end the input: read, then refused by the split, not as input.
  writeBytes(engine, input([["", ""]]));
  assert.equal(engine.mmm_split(1), ERROR_PREPARE);
});

const closeSeries = (got, want) =>
  got.length === want.length && got.every((v, i) => Math.abs(v - want[i]) <= 1e-12 * (want[i] === 0 ? 1 : Math.abs(want[i])));

// Checks a prepared table against the reference's: exact but for the series, within 1e-12.
function assertTable(name, got, want) {
  assert.equal(got.period, want.period, name);
  assert.equal(got.periods_per_year, want.periods_per_year);
  assert.deepEqual(got.starts, want.starts);
  assert.ok(closeSeries(got.kpi, want.kpi), `${name} kpi`);
  assert.equal(got.channels.length, want.channels.length);
  got.channels.forEach((ch, i) => {
    const w = want.channels[i];
    for (const key of ["name", "variable", "effect", "flags", "delivery_without_spend", "spend_without_delivery"]) {
      assert.deepEqual(ch[key], w[key], `${name} ${w.name} ${key}`);
    }
    assert.ok(closeSeries(ch.spend, w.spend) && closeSeries(ch.media, w.media), `${name} ${w.name}`);
    assert.ok(closeSeries(ch.media_history, w.media_history), `${name} ${w.name} media_history`);
    for (const key of ["frequency", "frequency_history"]) {
      assert.ok(w[key] === null ? ch[key] === null : closeSeries(ch[key], w[key]), `${name} ${w.name} ${key}`);
    }
  });
  assert.deepEqual(got.controls.map((c) => c.name), want.controls.map((c) => c.name));
  got.controls.forEach((ctl, j) => assert.ok(closeSeries(ctl.values, want.controls[j].values), `${name} ${ctl.name}`));
  assert.deepEqual(got.left_out, want.left_out);
  assert.deepEqual(Object.fromEntries(got.dropped_days.map((d) => [d.source, d.days])), want.dropped_days);
  assert.deepEqual(got.spread, want.spread);
  assert.deepEqual(got.overlap_days, want.overlap_days);
}

test("the tables of prepare.json are made as there, series within 1e-12", () => {
  for (const [name, c] of Object.entries(golden.tables)) {
    writeBytes(engine, packSpec(c.spec));
    assertTable(name, unpackPrepared(readBytes(engine, engine.mmm_prepare())), c.table);
  }
});

test("an overlap of the media files of a channel reaches the glue as media", () => {
  const spec = structuredClone(golden.tables.joined.spec);
  const first = spec.sources.find((s) => s.name === "social_first");
  const second = spec.sources.find((s) => s.name === "social_second");
  // Move the second file back so that its first week is the first file's last.
  const shift = second.days[0] - first.days[first.days.length - 1];
  second.days = second.days.map((d) => d - shift);
  writeBytes(engine, packSpec(spec));
  const got = unpackPrepared(readBytes(engine, engine.mmm_prepare()));
  assert.deepEqual(got.overlap_days, [
    { channel: "search", role: "spend", days: 7 },
    { channel: "social", role: "media", days: 7 },
  ]);
});

test("the refusals of prepare.json: kind, source, days and count as there", () => {
  for (const [name, c] of Object.entries(golden.errors)) {
    writeBytes(engine, packSpec(c.spec));
    assert.equal(engine.mmm_prepare(), ERROR_PREPARE, name);
    const [kind, source, count, days] = errorDetail((u) => [u.string(), u.string(), u.i32(), u.i32s()]);
    assert.equal(kind, c.error, name);
    if ("source" in c) assert.equal(source, c.source, name);
    if ("days" in c) assert.deepEqual(days, c.days, name);
    if ("count" in c) assert.equal(count, c.count, name);
  }
});

test("a packed spec that is cut short, too long or of an unknown role is refused as input", () => {
  const spec = Object.values(golden.tables)[0].spec;
  const bytes = packSpec(spec);
  writeBytes(engine, bytes.slice(0, bytes.length - 1));
  assert.equal(engine.mmm_prepare(), ERROR_INPUT);
  writeBytes(engine, Uint8Array.from([...bytes, 0]));
  assert.equal(engine.mmm_prepare(), ERROR_INPUT);
  // A count far past the bytes that follow.
  writeBytes(engine, new Packer().i32(0x7fffffff).bytes());
  assert.equal(engine.mmm_prepare(), ERROR_INPUT);
  writeBytes(engine, packSpec({ ...spec, sources: [{ ...spec.sources[0], role: "nothing" }] }));
  assert.equal(engine.mmm_prepare(), ERROR_INPUT);
  writeBytes(engine, new Packer().i32(1).i32(2).u8(0xc3).u8(0x28).u8(0).u8(0).i32(0).i32(0).i32(0).i32(0).i32(0).bytes());
  assert.equal(engine.mmm_prepare(), ERROR_INPUT);
});

test("a spec of the smallest items there can be is read whole, and refused by the preparation, not as input", () => {
  // `sources` sources, `channels` channels, `controls` controls and `intervals` intervals, each
  // of empty strings, no values and false flags, then the KPI's flag and the flag of a model of
  // days: the fewest bytes each can take.
  const spec = (sources, channels, controls, intervals) => {
    const p = new Packer().i32(sources);
    for (let i = 0; i < sources; i++) p.string("").u8(0).u8(0).i32s([]).f64s([]);
    p.i32(channels);
    for (let i = 0; i < channels; i++) p.string("").i32(0).i32(0).flag(false).flag(false).string("").flag(false);
    p.i32(controls);
    for (let i = 0; i < controls; i++) p.string("").flag(false).flag(false);
    p.i32(intervals);
    for (let i = 0; i < intervals; i++) p.string("").i32(0);
    return p.flag(false).flag(false).bytes();
  };
  // Enough of each that a count bound one byte larger per item would refuse them.
  for (const counts of [[13, 0, 0, 0], [0, 14, 0, 0], [0, 0, 5, 0], [0, 0, 0, 1]]) {
    writeBytes(engine, spec(...counts));
    assert.equal(engine.mmm_prepare(), ERROR_PREPARE, String(counts));
  }
});

test("weekly_3ch.csv through the entry alone: read, prepared and modelled as the dataset is", () => {
  const csvText = readFileSync(join(root, "bench/fixtures/synthetic/weekly_3ch.csv"), "utf8");
  const [, rows, columns] = readCsv(csvText);
  const header = csvRows(0, 1)[0];
  assert.deepEqual(header, ["date", "kpi", "search", "social", "video", "promo"]);
  const dates = readOutput(engine, engine.mmm_read_dates(0));
  const n = dates[0];
  assert.equal(n, rows - 1);
  assert.equal(dates.at(-1), 1, "weekly");
  const days = Array.from(dates.slice(1 + n, 1 + 2 * n));
  const column = (c) => {
    const out = readOutput(engine, engine.mmm_read_numbers(c));
    assert.equal(out[1 + n], 0, `no bad cell in ${header[c]}`);
    return Array.from(out.slice(1, 1 + n));
  };
  const roles = ["kpi", "spend", "spend", "spend", "control"];
  const sources = roles.map((role, i) => ({ name: header[i + 1], role, granularity: "week", days, values: column(i + 1) }));
  assert.equal(columns, header.length);
  const spec = {
    sources,
    channels: ["search", "social", "video"].map((name) => ({ name, spend: [name], media: [], reach: null, frequency: null, kind: "other", outcome: false })),
    controls: [{ source: "promo", mean: false, search_volume: false }],
    intervals: [],
  };
  writeBytes(engine, packSpec(spec));
  const table = unpackPrepared(readBytes(engine, engine.mmm_prepare()));
  // Weeks starting on Monday are the model's periods already: every value is the file's.
  const dataset = readDataset("weekly_3ch");
  assert.equal(table.period, "week");
  assert.deepEqual(table.starts, days);
  assert.deepEqual(table.kpi, dataset.kpi);
  table.channels.forEach((c, i) => {
    assert.deepEqual(c.spend, dataset.spend[i]);
    assert.deepEqual(c.media, dataset.spend[i]);
    assert.deepEqual([c.variable, c.effect, c.flags], ["media", "roi", []]);
  });
  assert.deepEqual(table.controls.map((c) => c.values), dataset.controls);
  // The model of the prepared table is the model of the dataset: the same quick estimate.
  const T = table.kpi.length;
  writeInput(engine, table.kpi);
  engine.mmm_set_kpi();
  table.controls.forEach((c) => {
    writeInput(engine, c.values);
    engine.mmm_push_control();
  });
  const priors = readOutput(engine, engine.mmm_default_priors(0));
  table.channels.forEach((c) => {
    writeInput(engine, [...priors, ...c.spend, ...c.media, ...new Array(T).fill(0)]);
    engine.mmm_push_channel(0, 0);
  });
  // The golden is computed with the baseline the synthetic datasets carry, not the default.
  const config = fixtureConfig(T, table.periods_per_year);
  const p = engine.mmm_build(config.n_knots, config.fourier_order, config.period, config.max_lag, config.season_sd, config.season_power, config.group_rho, -1, 1);
  const mode = readOutput(engine, engine.mmm_quick());
  assert.equal(mode.length, p);
  const golden = readGolden("quick.json").weekly_3ch.theta;
  mode.forEach((v, i) => assert.ok(Math.abs(v - golden[i]) <= 1e-3, `coordinate ${i}`));
});

// The geo of each row of a source of prepare_geo.json as readGeos gives it.
function geoColumn(cells) {
  const names = [...new Set(cells)];
  const at = new Map(names.map((name, i) => [name, i]));
  return { names, index: cells.map((cell) => at.get(cell)) };
}

const geoSpec = (spec) => ({ ...spec, sources: spec.sources.map((s) => ({ ...s, geos: s.geos ? geoColumn(s.geos) : null })) });

// A series of a geo table in layout order, whatever its rows.
const flat = (series) => series?.flat() ?? null;

test("the tables of prepare_geo.json are made as there, series within 1e-12", () => {
  for (const [name, { spec, table: want }] of Object.entries(geoGolden.tables)) {
    const { table, ...head } = prepareGeo(engine, geoSpec(spec));
    assert.deepEqual(head, { geos: want.geos, population: want.population, ignored_population: want.ignored_population, ignored_population_count: want.ignored_population_count, absent_geos: want.absent_geos }, name);
    const G = want.geos.length;
    if (G > 0) {
      const T = table.starts.length;
      assert.deepEqual(table.kpi.map((row) => row.length), new Array(G).fill(T));
      // The project's controls come first, then the declared periods, which are no means.
      assert.deepEqual(table.controls.map((c) => c.mean), table.controls.map((_, k) => spec.controls[k]?.mean ?? false), name);
      // A national channel is one series, any other a row per geo.
      for (const c of table.channels) assert.equal(c.spend.length, c.flags.includes("national_only") ? T : G, c.name);
      // So is its media before the KPI, as long in every geo and for every channel.
      const before = (c) => (c.flags.includes("national_only") ? [c.media_history] : c.media_history).map((row) => row.length);
      assert.ok(new Set(table.channels.flatMap(before)).size <= 1, name);
      assert.deepEqual(table.channels.flatMap((c, i) => (c.flags.includes("national_only") ? [i] : [])), want.national_only);
    }
    const channels = table.channels.map((c) => ({
      ...c,
      spend: flat(c.spend),
      media: flat(c.media),
      media_history: flat(c.media_history),
      frequency: flat(c.frequency),
      frequency_history: flat(c.frequency_history),
      flags: c.flags.filter((f) => f !== "national_only"),
    }));
    const controls = table.controls.map((c) => ({ ...c, values: flat(c.values) }));
    assertTable(name, { ...table, kpi: flat(table.kpi), channels, controls }, want.table);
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
  for (const index of [-1, 3]) {
    const [sales, ...rest] = spec.sources;
    const geos = { names: sales.geos.names, index: [index, ...sales.geos.index.slice(1)] };
    assert.equal(prepareCode(packGeoSpec({ ...spec, sources: [{ ...sales, geos }, ...rest] })), ERROR_INPUT);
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
  assert.equal(engine.mmm_set_geo_kpi(G), 8);
  assert.throws(() => prepared(G + 1), (e) => e.detail.kind === "too_many_geos");
  writeInput(engine, new Array(8 * (G + 1)).fill(1));
  assert.equal(engine.mmm_set_geo_kpi(G + 1), ERROR_INPUT);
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
  const { geos, population, ignored_population, table } = prepareGeo(engine, {
    sources,
    channels: ["search", "social", "tv"].map(channel),
    controls: [
      { source: "temperature", mean: true, search_volume: false },
      { source: "holiday", mean: false, search_volume: false },
    ],
    intervals: [],
    population: { geos: people.geos.names, values: people.numbers("population") },
    groups: [],
    country: false,
  });
  const description = readGolden("geo.json").geo_small;
  const d = readGeoDataset("geo_small", description);
  assert.deepEqual([geos, population, ignored_population], [d.geos, d.population, []]);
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
    periodsPerYear: table.periods_per_year,
    config: fixtureConfig(T, WEEKS_PER_YEAR),
    kpiValue: d.kpi_value,
  });
  assert.equal(buildGeo(engine, model(table.channels)), description.n_params);
  const prepared = quick(engine);
  buildGeo(engine, model(d.channels.map((c, i) => ({ ...c, spend: d.spend[i], media: d.media[i], frequency: d.frequency[i] }))));
  assert.deepEqual(prepared, quick(engine));
  readGolden("quick_geo.json").geo_small.theta.forEach((v, i) => assert.ok(Math.abs(prepared[i] - v) <= 1e-2, `coordinate ${i}`));
});
