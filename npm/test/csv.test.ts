import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { toCsv } from "../src/csv.ts";

const golden = JSON.parse(readFileSync(new URL("../../bench/golden/text.json", import.meta.url), "utf8")) as {
  csv_cells: { text: string; out: string }[];
};

test("toCsv writes every csv_cells case of text.json as the reference does", () => {
  assert.ok(golden.csv_cells.length > 0);
  for (const { text, out } of golden.csv_cells) {
    assert.equal(toCsv([[text]]), `﻿${out}\r\n`, JSON.stringify(text));
  }
});

test("tables for a spreadsheet keep names that start like formulas from being read as formulas", () => {
  const csv = toCsv([
    ["name", "value"],
    ["=SUM(A1)", -1.5],
    ["+1", NaN],
    ["@x", 2],
    ["-y", null],
    ["\tz", 0],
    ['a,"b"', 1e-7],
    [" padded", 3],
    ["改行\nあり", 4],
  ]);
  assert.equal(
    csv,
    "﻿name,value\r\n'=SUM(A1),-1.5\r\n'+1,\r\n'@x,2\r\n'-y,\r\n'\tz,0\r\n\"a,\"\"b\"\"\",1e-7\r\n\" padded\",3\r\n\"改行\nあり\",4\r\n",
  );
});
