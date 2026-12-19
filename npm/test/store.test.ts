import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
// @ts-ignore: the glue is JavaScript.
import * as glue from "../../engine_worker/js/engine.mjs";
import { MAGIC, MAX_PROJECT_BYTES, isSafePath, pack, unpack } from "../src/container.ts";
import { EFFECTS, FLAGS, GRANULARITIES, INPUT_FLAGS, LEVELS, PRIOR_KEYS, VARIABLES } from "../src/names.ts";
import { readRun, runFiles, type RunConfig } from "../src/store.ts";
import type { Model, Results, Run, Summary } from "../src/types.ts";
import { FormatError, model, parseJson, preparedTable, results, toJson } from "../src/validate.ts";
import { ENGINE_VERSION } from "../src/version.ts";
import { DEFAULT_SAMPLER, MAX_CHAINS, samplerSettings } from "../src/settings.ts";

const bytes = (s: string) => new TextEncoder().encode(s);
const s = (mean: number): Summary => ({ mean, q05: mean - 1, q50: mean, q95: mean + 1 });

const MODEL: Model = {
  kpi: [10, 12, 11],
  controls: [[0, 1, 0]],
  channels: [
    { name: "検索", variable: "media", effect: "roi", spend: [1, 2, 3], media: [1, 2, 3], frequency: null, flags: ["demand_harvesting", "reported_kpi"] },
    { name: "=SUM(A1)", variable: "reach_frequency", effect: "share", spend: [0, 0, 0], media: [5, 6, 7], frequency: [1, 2, 1] },
  ],
  periodsPerYear: 52,
};

const RESULTS: Results = {
  multipliers: [0, 1],
  baseline: [s(1), s(2), s(3)],
  contributions: [
    [s(1), s(1), s(1)],
    [s(2), s(2), s(2)],
  ],
  baseline_share: s(0.7),
  channels: MODEL.channels.map((c, i) => ({
    name: c.name,
    contribution: s(3),
    roi: i === 1 ? { mean: NaN, q05: NaN, q50: NaN, q95: NaN } : s(2),
    share: s(0.1),
    marginal_roi: s(1),
    response_curve: [s(0), s(3)],
    reliability: {
      label: "medium",
      flags: ["wide_interval"],
      contraction: 0.5,
      interval_ratio: 1,
      rhat: NaN,
      ess_bulk: 400,
      active_periods: 3,
      variation: 0.2,
      max_correlation: 0.1,
      max_correlation_with: 1 - i,
    },
  })),
  run: { data_level: "low", points_per_effect: 1.5, divergent: 0, draws: 4, flags: [], kpi_like_controls: [] },
};

const RUN: Run = {
  chains: [
    { draws: Float64Array.from([1, 2, 3, 4]), divergent: 0, step: 0.5 },
    { draws: Float64Array.from([5, 6, 7, 8]), divergent: 1, step: 0.25 },
  ],
  results: RESULTS,
};

const CONFIG: RunConfig = {
  engine: ENGINE_VERSION,
  prepared: "ab".repeat(32),
  model: MODEL,
  sampler: { seed: 1, chains: 2, warmup: 10, draws: 2, targetAccept: 0.9, multipliers: [0, 1] },
  created: 0,
};

function filesOf(config: RunConfig, run: Run) {
  const byName = new Map(runFiles(config, run).map((e) => [e.path, e.bytes]));
  return { config: byName.get("config.json")!, draws: byName.get("draws.f64")!, stats: byName.get("stats.json")!, summary: byName.get("summary.json")! };
}

test("the engine version is the version of moon.mod", () => {
  const mod = readFileSync(new URL("../../moon.mod", import.meta.url), "utf8");
  assert.equal(mod.match(/^version = "([^"]+)"$/m)?.[1], ENGINE_VERSION);
});

test("the names of levels, flags, priors and granularities are those the glue reads the engine with", () => {
  assert.deepEqual([...LEVELS], glue.LEVELS);
  assert.deepEqual([...FLAGS], glue.FLAGS);
  assert.deepEqual([...INPUT_FLAGS], glue.INPUT_FLAGS);
  assert.deepEqual([...PRIOR_KEYS], glue.PRIOR_KEYS);
  assert.deepEqual([...GRANULARITIES], glue.GRANULARITIES);
  // The glue codes a variable and an effect by their place in these lists.
  assert.deepEqual([...VARIABLES], ["media", "reach_frequency"]);
  assert.deepEqual([...EFFECTS], ["roi", "share"]);
});

test("the sampler's defaults are the engine's constants", () => {
  const source = readFileSync(new URL("../../sampler/settings.mbt", import.meta.url), "utf8");
  const constant = (name: string) => Number(source.match(new RegExp(`^pub const ${name} : \\w+ = (\\S+)$`, "m"))?.[1]);
  assert.deepEqual(
    { chains: constant("SAMPLER_CHAINS"), warmup: constant("SAMPLER_WARMUP"), draws: constant("SAMPLER_DRAWS"), targetAccept: constant("SAMPLER_TARGET_ACCEPT") },
    { ...DEFAULT_SAMPLER },
  );
});

test("JSON writes NaN as null and reads it back as NaN where a number may be missing, and refuses __proto__", () => {
  assert.equal(toJson({ a: NaN, b: [Infinity, 1] }), '{"a":null,"b":[null,1]}');
  assert.deepEqual(results(parseJson(toJson(RESULTS), "r"), 3, 2), RESULTS);
  assert.throws(() => parseJson('{"a":{"__proto__":{"x":1}}}', "f"), FormatError);
  assert.throws(() => parseJson("{", "f"), FormatError);
  // A number the model needs is never missing.
  assert.throws(() => model(parseJson(toJson({ ...MODEL, kpi: [1, NaN, 2] }), "m")), FormatError);
});

test("a model, a prepared table and results are checked field by field into fresh objects", () => {
  assert.deepEqual(model(JSON.parse(toJson({ ...MODEL, extra: 1 }))), MODEL);
  assert.throws(() => model({ ...MODEL, controls: [[1, 2]] }), /controls\[0\]: not 3 long/);
  assert.throws(() => model({ ...MODEL, channels: [{ ...MODEL.channels[0], variable: "tv" }] }), FormatError);
  assert.throws(() => model({ ...MODEL, kpi: [] }), FormatError);
  assert.throws(() => results(JSON.parse(toJson(RESULTS)), 3, 3), FormatError);
  assert.throws(() => results({ ...JSON.parse(toJson(RESULTS)), multipliers: [0] }), FormatError);
  // The controls that are the KPI again: each once, whole numbers from 0; absent in an older run.
  const withRun = (k: unknown) => ({ ...JSON.parse(toJson(RESULTS)), run: { ...JSON.parse(toJson(RESULTS)).run, kpi_like_controls: k } });
  assert.deepEqual(results(withRun([0, 2]), 3, 2).run.kpi_like_controls, [0, 2]);
  for (const bad of [[1, 1], [-1], [0.5], ["0"], [100000]]) assert.throws(() => results(withRun(bad), 3, 2), FormatError, JSON.stringify(bad));
  const { kpi_like_controls: _dropped, ...olderRun } = JSON.parse(toJson(RESULTS)).run;
  assert.deepEqual(results({ ...JSON.parse(toJson(RESULTS)), run: olderRun }, 3, 2).run.kpi_like_controls, []);
  const table = {
    period: "week",
    periods_per_year: 52,
    starts: [0, 7, 14],
    kpi: [1, 2, 3],
    channels: [],
    controls: [{ name: "c", values: [1, 2, 3] }],
    left_out: [],
    dropped_days: [{ source: "s", days: 2 }],
    spread: [],
    overlap_days: [],
  };
  assert.deepEqual(preparedTable(table), table);
  const flagged = { name: "a", variable: "media", effect: "roi", spend: [1, 2, 3], media: [1, 2, 3], frequency: null, delivery_without_spend: [], spend_without_delivery: [] };
  const withFlags = { ...table, channels: [{ ...flagged, flags: ["reported_outcome", "no_search_volume", "demand_harvesting", "reported_kpi"] }] };
  assert.deepEqual(preparedTable(withFlags), withFlags);
  assert.throws(() => preparedTable({ ...table, channels: [{ ...flagged, flags: ["small_effect"] }] }), /flags\[0\]/);
  assert.throws(() => model({ ...MODEL, channels: [{ ...MODEL.channels[0], flags: ["negative_baseline"] }] }), /flags\[0\]/);
  // A run summarised before the baseline share was: read with a share that is not a number.
  const { baseline_share: _, ...older } = JSON.parse(toJson(RESULTS));
  assert.deepEqual(results(older, 3, 2).baseline_share, { mean: NaN, q05: NaN, q50: NaN, q95: NaN });
  assert.throws(() => preparedTable({ ...table, starts: [0, 7] }), FormatError);
  assert.throws(() => preparedTable({ ...table, period: "year" }), FormatError);
  const { overlap_days: _overlaps, ...stored } = table;
  assert.deepEqual(preparedTable(stored).overlap_days, []);
  const overlapping = { ...table, overlap_days: [{ channel: "a", role: "media", days: 7 }] };
  assert.deepEqual(preparedTable(overlapping), overlapping);
  assert.throws(() => preparedTable({ ...table, overlap_days: [{ channel: "a", role: "reach", days: 7 }] }), /overlap_days\[0\]\.role/);
  assert.throws(() => preparedTable({ ...table, overlap_days: [{ channel: "a", role: "spend", days: 1.5 }] }), /overlap_days\[0\]\.days/);
});

test("a run's files read back as the run, draws and labels included", () => {
  const read = readRun(filesOf(CONFIG, RUN));
  assert.deepEqual(read.run, RUN);
  assert.deepEqual(read.config, CONFIG);
});

test("a run whose files disagree is refused", () => {
  const files = filesOf(CONFIG, RUN);
  const uneven = { ...RUN, chains: [RUN.chains[0], { ...RUN.chains[1], draws: Float64Array.from([1, 2]) }] };
  assert.throws(() => readRun(filesOf(CONFIG, uneven)), /stats.json/);
  const odd = { ...RUN, chains: RUN.chains.map((c) => ({ ...c, draws: c.draws.slice(0, 3) })) };
  assert.throws(() => readRun(filesOf(CONFIG, odd)), /stats.json/);
  assert.throws(() => readRun(filesOf({ ...CONFIG, sampler: { ...CONFIG.sampler, draws: 2.5 } }, RUN)), FormatError);
  assert.throws(() => readRun(filesOf({ ...CONFIG, sampler: { ...CONFIG.sampler, targetAccept: 1 } }, RUN)), /config.json.sampler/);
  assert.throws(() => readRun({ ...files, draws: files.draws.slice(8) }), /draws.f64/);
  assert.throws(() => readRun({ ...files, stats: bytes("[]") }), /stats.json/);
  assert.throws(() => readRun({ ...files, config: bytes(toJson({ ...JSON.parse(new TextDecoder().decode(files.config)), version: 2 })) }), /version 2/);
  const fewerChannels = filesOf({ ...CONFIG, model: { ...MODEL, channels: MODEL.channels.slice(0, 1) } }, RUN);
  assert.throws(() => readRun(fewerChannels), /summary.json/);
});

test("a project file holds its files byte for byte", () => {
  const entries = [
    { path: "project.json", bytes: bytes("{}") },
    { path: "sources/0", bytes: Uint8Array.from([0, 255, 1]) },
    { path: "runs/r-1/draws.f64", bytes: new Uint8Array(0) },
  ];
  const file = pack(entries);
  assert.deepEqual([...file.slice(0, 8)], [...MAGIC]);
  assert.deepEqual(unpack(file), entries);
  assert.deepEqual(unpack(pack([])), []);
});

test("a project file that departs from its layout is refused whole", () => {
  const file = pack([{ path: "project.json", bytes: bytes("{}") }]);
  const contentsLength = new DataView(file.buffer).getUint32(8, true);
  const withContents = (contents: object) => {
    const c = bytes(JSON.stringify(contents));
    const out = new Uint8Array(12 + c.length + 2);
    out.set(MAGIC);
    new DataView(out.buffer).setUint32(8, c.length, true);
    out.set(c, 12);
    return out;
  };
  const files = (list: unknown) => withContents({ format: "mbt-mmm-project-file", version: 1, files: list });
  assert.throws(() => unpack(file.slice(0, 11)), /no header/);
  assert.throws(() => unpack(Uint8Array.from([1, ...file.slice(1)])), /no header/);
  assert.throws(() => unpack(file.slice(0, -1)), /out of bounds/);
  assert.throws(() => unpack(Uint8Array.from([...file, 0])), /after the last file/);
  const longContents = file.slice();
  new DataView(longContents.buffer).setUint32(8, contentsLength + 1000, true);
  assert.throws(() => unpack(longContents), /out of bounds/);
  assert.throws(() => unpack(withContents({ format: "zip", version: 1, files: [] })), /another format/);
  assert.throws(() => unpack(withContents({ format: "mbt-mmm-project-file", version: 2, files: [] })), /version 2/);
  assert.throws(() => unpack(files([{ path: "../x", size: 2 }])), /cannot be stored/);
  assert.throws(() => unpack(files([{ path: "/x", size: 2 }])), /cannot be stored/);
  assert.throws(() => unpack(files([{ path: "a", size: 1 }, { path: "a", size: 1 }])), /twice/);
  assert.throws(() => unpack(files([{ path: "a", size: -2 }])), FormatError);
  assert.throws(() => unpack(files([{ path: "a", size: 1.5 }])), FormatError);
  assert.throws(() => unpack(files([{ path: "a", size: 3 }])), /out of bounds/);
  assert.throws(() => unpack(withContents({ __proto__: null, format: "mbt-mmm-project-file" })), FormatError);
  assert.throws(() => unpack({ length: MAX_PROJECT_BYTES + 1 } as Uint8Array), /too large/);
  assert.throws(() => pack([{ path: "a/../b", bytes: new Uint8Array(0) }]), FormatError);
});

test("only relative paths of plain names can be stored", () => {
  for (const path of ["project.json", "sources/0", "runs/0b8f-11/summary.json"]) assert.ok(isSafePath(path), path);
  for (const path of ["", ".", "..", "a//b", ".hidden", "a/", "a\\b", "名前", "a b"]) assert.ok(!isSafePath(path), path);
});

test("sampler settings fill in the defaults and refuse what a run cannot be made with", () => {
  assert.deepEqual(samplerSettings({ seed: 3 }), { seed: 3, ...DEFAULT_SAMPLER, multipliers: [0, 0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2] });
  assert.equal(samplerSettings({ seed: 0, chains: MAX_CHAINS }).chains, MAX_CHAINS);
  const bad = [
    { seed: -1 },
    { seed: 2 ** 53 },
    { seed: 1.5 },
    { seed: 1, chains: 0 },
    { seed: 1, chains: MAX_CHAINS + 1 },
    { seed: 1, warmup: -1 },
    { seed: 1, warmup: 0.5 },
    { seed: 1, draws: 0 },
    { seed: 1, draws: 2000.5 },
    { seed: 1, targetAccept: 0 },
    { seed: 1, targetAccept: 1 },
    { seed: 1, targetAccept: NaN },
    { seed: 1, multipliers: [1, -0.5] },
    { seed: 1, multipliers: [Infinity] },
    { seed: 1, multipliers: [0, 2, 1] },
    { seed: 1, multipliers: [0, 1, 1] },
  ];
  for (const options of bad) assert.throws(() => samplerSettings(options), RangeError, JSON.stringify(options));
});
