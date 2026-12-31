import assert from "node:assert/strict";
import { test } from "node:test";
import { EngineError } from "../src/client.ts";
import { LIMITS } from "../src/limits.ts";
import { bytesOfRows } from "../src/rows.ts";

const text = (rows: object[]) => new TextDecoder().decode(bytesOfRows(rows));

test("rows are written with a column for each name in the order they first appear, every cell quoted", () => {
  assert.equal(text([{ date: "2026-01-05", 売上: 1200.5 }, {}, { tv: 3n, date: 'a"b\n,' }]), '"date","売上","tv"\n"2026-01-05","1200.5",""\n"","",""\n"a""b\n,","","3"');
  assert.equal(text([]), "");
});

test("null, undefined, NaN and a missing name are blank; a boolean is 1 or 0; infinity stays to be refused as a number", () => {
  assert.equal(text([{ a: null, b: undefined, c: NaN, d: true, e: false, f: Infinity, g: "=x" }]), '"a","b","c","d","e","f","g"\n"","","","1","0","Infinity","=x"');
  assert.equal(text([{ a: 1 }, JSON.parse('{"__proto__": 2}')]), '"a","__proto__"\n"1",""\n"","2"');
});

test("a date is its day, of UTC at midnight there and of the machine's time zone otherwise", () => {
  const zone = process.env.TZ;
  try {
    for (const tz of ["UTC", "Asia/Tokyo", "America/Los_Angeles"]) {
      process.env.TZ = tz;
      const days = [new Date("2026-01-05"), new Date(2026, 0, 5), new Date(2026, 6, 5, 9, 30), new Date(1969, 0, 5), new Date(NaN)];
      assert.equal(text(days.map((d) => ({ d }))), '"d"\n"2026-01-05"\n"2026-01-05"\n"2026-07-05"\n"1969-01-05"\n"Invalid Date"', tz);
      // Readers of Excel files may give a day some seconds before its midnight, as the zone's offset once had them.
      assert.equal(text([{ d: new Date(2026, 0, 4, 23, 59, 17) }, { d: new Date(2026, 0, 5, 23, 58, 59) }]), '"d"\n"2026-01-05"\n"2026-01-05"', tz);
    }
  } finally {
    if (zone === undefined) delete process.env.TZ;
    else process.env.TZ = zone;
  }
});

test("a text at midnight is its day, and one at another time stays as it is", () => {
  for (const d of ["2026-01-05T00:00", "2026-01-05T00:00:00", "2026-01-05T00:00:00.000Z", "2026-01-05T00:00:00+09:00"]) assert.equal(text([{ d }]), '"d"\n"2026-01-05"', d);
  for (const d of ["2026-01-04T15:00:00.000Z", "2026-01-05T00:00:01Z", "2026-01-05T00:00:00.001Z"]) assert.equal(text([{ d }]), `"d"\n"${d}"`);
});

test("what is no row or no value is refused with its place", () => {
  for (const row of [null, 3, "a", [1]]) assert.throws(() => bytesOfRows([{ a: 1 }, row as any]), { name: "TypeError", message: /row 2 is not an object/ });
  for (const value of [{}, [1], () => 1, Symbol("a")]) assert.throws(() => bytesOfRows([{ a: value }]), { name: "TypeError", message: /"a" of row 1/ });
});

test("rows past a limit of a file are refused as the file would be, before their text is made", () => {
  const refusal = (rows: object[]) => {
    try {
      bytesOfRows(rows);
    } catch (error: any) {
      return error instanceof EngineError && [error.code, error.detail];
    }
    return null;
  };
  const row = (columns: number) => Object.fromEntries(Array.from({ length: columns }, (_, i) => [`c${i}`, 1]));
  assert.deepEqual(refusal(new Array(LIMITS.rows).fill({})), ["csv", { kind: "too_many_rows", line: LIMITS.rows + 1 }]);
  assert.equal(refusal([row(LIMITS.columns)]), null);
  assert.deepEqual(refusal([{}, row(LIMITS.columns + 1)]), ["csv", { kind: "too_many_columns", line: 3 }]);
  assert.deepEqual(refusal(new Array(LIMITS.cells / LIMITS.columns + 1).fill(row(LIMITS.columns))), ["csv", { kind: "too_many_cells", line: -1 }]);
  const long = { a: "x".repeat(LIMITS.fileBytes / 8) };
  assert.equal(refusal(new Array(7).fill(long)), null);
  assert.deepEqual(refusal(new Array(8).fill(long)), ["csv", { kind: "too_large", line: -1 }]);
});
