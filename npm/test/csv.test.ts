import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { toCsv } from "../src/result.ts";

const golden = JSON.parse(readFileSync(new URL("../../bench/golden/text.json", import.meta.url), "utf8")) as {
  csv_cells: { text: string; out: string }[];
};

test("toCsv writes every csv_cells case of text.json as the reference does", () => {
  assert.ok(golden.csv_cells.length > 0);
  for (const { text, out } of golden.csv_cells) {
    assert.equal(toCsv([[text]]), `﻿${out}\r\n`, JSON.stringify(text));
  }
});
