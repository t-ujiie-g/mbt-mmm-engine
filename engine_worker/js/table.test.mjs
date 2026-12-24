// The data preparation through the wasm-gc entry: the cases of text.json and prepare.json, with the
// bounds of the MoonBit tests (docs/dev/COMMANDS.md "MoonBit").
//   node --test engine_worker/js/table.test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { test } from "node:test";
import { fixtureConfig, hex, readDataset, readGolden, root } from "../../bench/lib/harness.mjs";
import { ERRORS } from "./codes.mjs";
import { build, quick } from "./engine.mjs";
import { MAX_INPUT_BYTES, Packer, Unpacker, readBytes, readOutput, writeBytes } from "./host.mjs";
import { packSpec, splitValues, unpackPrepared } from "./table.mjs";
import { assertTable, csvRows, encode, engine, freshEngine, quoted, readCsv, specOf, splitInput } from "./testing.mjs";

const { input: ERROR_INPUT, csv: ERROR_CSV, prepare: ERROR_PREPARE } = ERRORS;
// `MAX_FILE_BYTES` of the engine (docs/dev/FORMATS.md "Limits").
const { max_file_bytes: MAX_FILE_BYTES } = readGolden("text.json").limits;
const text = readGolden("text.json");
const golden = readGolden("prepare.json");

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
  const fresh = await freshEngine();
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
});

test("a text is refused over the bytes a file within the limit can become, and over the characters it can hold", () => {
  const tooLarge = () => {
    assert.equal(engine.mmm_read_csv(0), ERROR_CSV);
    assert.deepEqual(errorDetail((u) => [u.string(), u.i32()]), ["too_large", -1]);
  };
  // Refused before the text is decoded: these bytes are not UTF-8. At the limit they are decoded.
  writeBytes(engine, new Uint8Array(3 * MAX_FILE_BYTES + 1).fill(0xff));
  tooLarge();
  writeBytes(engine, new Uint8Array(3 * MAX_FILE_BYTES).fill(0xff));
  assert.equal(engine.mmm_read_csv(0), ERROR_INPUT);
  // Decoded, then refused by its characters.
  writeBytes(engine, new Uint8Array(MAX_FILE_BYTES + 1).fill(0x61));
  tooLarge();
});

test("a Shift_JIS file within the limit is read when its UTF-8 is over it", () => {
  // Half-width katakana: one byte each in Shift_JIS, three in UTF-8.
  const cell = "\uff71".repeat(9000);
  const rows = 2000;
  const text = `a\n${`${cell}\n`.repeat(rows)}`;
  const utf8 = encode(text);
  assert.ok(text.length < MAX_FILE_BYTES && utf8.length > MAX_FILE_BYTES);
  writeBytes(engine, utf8);
  assert.deepEqual([...readOutput(engine, engine.mmm_read_csv(0))].slice(1, 3), [rows + 1, 1]);
  assert.deepEqual(csvRows(rows, 1), [[cell]]);
  engine.mmm_drop_csv();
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

test("the glue gives the lists of prepare.json, a blank value read as none", () => {
  for (const s of golden.split_lists.filter((s) => s.keys.length > 0)) {
    readCsv(["key", ...s.keys.map(quoted)].join("\n"));
    if (s.error) {
      assert.throws(() => splitValues(engine, 0, s.values), (e) => e.code === "prepare" && e.detail.kind === s.error);
      continue;
    }
    const { names, totals } = splitValues(engine, 0, s.values);
    assert.deepEqual([names, Array.from(totals)], [s.names, s.totals]);
  }
  assert.throws(() => splitValues(engine, 9, [1]), (e) => e.code === "input");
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

test("the tables of prepare.json are made as there, series within 1e-12", () => {
  for (const [name, c] of Object.entries(golden.tables)) {
    writeBytes(engine, packSpec(specOf(c.spec)));
    assertTable(name, unpackPrepared(readBytes(engine, engine.mmm_prepare())), c.table);
  }
});

test("an overlap of the media files of a channel reaches the glue as media", () => {
  const spec = specOf(golden.tables.joined.spec);
  const first = spec.sources.find((s) => s.name === "social_first");
  const second = spec.sources.find((s) => s.name === "social_second");
  // Move the second file back so that its first week is the first file's last.
  const shift = second.days[0] - first.days[first.days.length - 1];
  second.days = second.days.map((d) => d - shift);
  writeBytes(engine, packSpec(spec));
  const got = unpackPrepared(readBytes(engine, engine.mmm_prepare()));
  assert.deepEqual(got.overlapDays, [
    { channel: "search", role: "spend", days: 7 },
    { channel: "social", role: "media", days: 7 },
  ]);
});

test("the refusals of prepare.json: kind, source, days and count as there", () => {
  for (const [name, c] of Object.entries(golden.errors)) {
    writeBytes(engine, packSpec(specOf(c.spec)));
    assert.equal(engine.mmm_prepare(), ERROR_PREPARE, name);
    const [kind, source, count, days] = errorDetail((u) => [u.string(), u.string(), u.i32(), u.i32s()]);
    assert.equal(kind, c.error, name);
    if ("source" in c) assert.equal(source, c.source, name);
    if ("days" in c) assert.deepEqual(days, c.days, name);
    if ("count" in c) assert.equal(count, c.count, name);
  }
});

test("a packed spec that is cut short, too long or of an unknown role is refused as input", () => {
  const spec = specOf(Object.values(golden.tables)[0].spec);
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
  // `sources` sources, `channels` channels, `controls` controls, `mediators` mediators and `intervals` intervals, each
  // of empty strings, no values and false flags, then the KPI's flag and the flag of a model of
  // days: the fewest bytes each can take.
  const spec = (sources, channels, controls, mediators, intervals) => {
    const p = new Packer().i32(sources);
    for (let i = 0; i < sources; i++) p.string("").u8(0).u8(0).i32s([]).f64s([]);
    p.i32(channels);
    for (let i = 0; i < channels; i++) p.string("").i32(0).i32(0).flag(false).flag(false).string("").flag(false);
    p.i32(controls);
    for (let i = 0; i < controls; i++) p.string("").flag(false).flag(false);
    p.i32(mediators);
    for (let i = 0; i < mediators; i++) p.string("").flag(false);
    p.i32(intervals);
    for (let i = 0; i < intervals; i++) p.string("").i32(0);
    return p.flag(false).flag(false).bytes();
  };
  // Enough of each that a count bound one byte larger per item would refuse them.
  for (const counts of [[13, 0, 0, 0, 0], [0, 14, 0, 0, 0], [0, 0, 5, 0, 0], [0, 0, 0, 5, 0], [0, 0, 0, 0, 1]]) {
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
    controls: [{ source: "promo", mean: false, searchVolume: false }],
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
  // The golden is computed with the baseline the synthetic datasets carry, not the default.
  const T = table.kpi.length;
  const controls = table.controls.map((c) => c.values);
  const config = fixtureConfig(T, table.periodsPerYear);
  const p = build(engine, { kpi: table.kpi, controls, channels: table.channels, periodsPerYear: table.periodsPerYear, config });
  const mode = quick(engine);
  assert.equal(mode.length, p);
  const golden = readGolden("quick.json").weekly_3ch.theta;
  mode.forEach((v, i) => assert.ok(Math.abs(v - golden[i]) <= 1e-3, `coordinate ${i}`));
});
