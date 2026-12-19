// Measures reading a CSV with the `table` package at the sizes of its limits (docs/dev/FORMATS.md
// "Input files"): the time of `read_csv`, of reading every numeric cell with `read_number` and
// every date with `read_date`, and the memory the text and the cells take. The text is a
// synthetic export of an ad platform built inside the wasm (one row a day and campaign; dates,
// names, counts, amounts in quotes with a separator, percentages), so no file is read.
//
//   node --expose-gc bench/table.mjs [--browsers]
//
// Writes bench/results/table.json. Run alone on the dev machine (AGENTS.md §5). Memory is what
// the runtime reports: in Node the heap after a collection, in Chrome `performance.memory` (no
// collection can be asked for, so it is rougher), elsewhere nothing.
import { buildEntry, hex, run } from "./lib/harness.mjs";

const SHAPES = [
  { name: "3 years x 50 campaigns, 8 columns", rows: 54750, columns: 8 },
  { name: "the most rows (999,999 after the header), 5 columns", rows: 999999, columns: 5 },
  { name: "near the size limit, 8 columns", rows: 700000, columns: 8 },
  { name: "the most columns (500), 2,000 rows", rows: 2000, columns: 500 },
];

async function measureTable(wasmBytes, datasets) {
  // Defined here, not at the top of the module: the function also runs in the page alone.
  const REPEATS = 3;
  const { instance } = await WebAssembly.instantiate(wasmBytes, {});
  const e = instance.exports;
  const heap = () => {
    globalThis.gc?.();
    const node = globalThis.process?.memoryUsage?.();
    if (node) return node.heapUsed;
    return globalThis.performance?.memory?.usedJSHeapSize ?? null;
  };
  const megabytes = (bytes) => (bytes === null ? null : Math.round(bytes / 1e5) / 10);
  const timed = (call) => {
    const start = performance.now();
    const value = call();
    return [value, performance.now() - start];
  };
  const out = { datasets: {}, fingerprint: "" };
  for (const shape of datasets) {
    e.bench_drop_csv();
    const empty = heap();
    const length = e.bench_make_csv(shape.rows, shape.columns, 1);
    const withText = heap();
    const csvMs = [];
    let rows = 0;
    for (let i = 0; i < REPEATS; i++) {
      const [read, ms] = timed(() => e.bench_read_csv(1));
      rows = read;
      csvMs.push(ms);
    }
    const withCells = heap();
    const [numbers, numbersMs] = timed(() => e.bench_read_numbers());
    const [dates, datesMs] = timed(() => e.bench_read_dates());
    const cells = shape.rows * (shape.columns - 2);
    out.datasets[shape.name] = {
      rows: shape.rows,
      columns: shape.columns,
      code_units: length,
      share_of_max_file_bytes: Math.round((length / e.bench_max_file_bytes()) * 100) / 100,
      rows_read: rows,
      read_csv_ms: csvMs.map((ms) => Math.round(ms)),
      read_number_ms: Math.round(numbersMs),
      read_number_ns_per_cell: Math.round((numbersMs * 1e6) / cells),
      read_date_ms: Math.round(datesMs),
      heap_text_mb: empty === null ? null : megabytes(withText - empty),
      heap_cells_mb: empty === null ? null : megabytes(withCells - withText),
    };
    out.fingerprint += `${rows} ${hex(numbers)} ${hex(dates)} `;
    e.bench_drop_csv();
  }
  return out;
}

await run({ name: "table", variants: { engine: buildEntry() }, datasets: SHAPES, measure: measureTable });
