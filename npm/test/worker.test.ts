import assert from "node:assert/strict";
import { test } from "node:test";
import { WEEKS_PER_YEAR, buildEntry, fixtureConfig, readDescribed, readGolden } from "../../bench/lib/harness.mjs";
import { bytesOfRows } from "../src/rows.ts";
import { MAX_MULTIPLIERS } from "../src/settings.ts";

const wasm = buildEntry(undefined, "_build/wasm-gc/release/build/engine_worker/engine_worker.wasm");

// The worker in this process: its answers go to the call that waits for them.
let answer: (message: any) => void = () => {};
const worker: any = { postMessage: (message: any) => answer(message) };
Object.assign(globalThis, { self: worker });
await import("../src/worker.ts");

const call = (op: string, args: object): Promise<any> =>
  new Promise((resolve) => {
    answer = resolve;
    worker.onmessage({ data: { type: "call", id: 1, op, ...args } });
  });

test("a call before the engine is loaded is answered with an error", async () => {
  assert.equal((await call("defaultReallocation", {})).error.message, "the engine has not been loaded");
  worker.onmessage({ data: { type: "init", module: new WebAssembly.Module(wasm) } });
  assert.deepEqual((await call("defaultReallocation", {})).value, { range: 0.3, steps: 1000 });
});

test("each operation refuses arguments of another shape before they reach the engine", async () => {
  const kpi = [3, 5, 4, 6, 8, 7, 9, 8, 11, 10];
  const spend = [1, 2, 1, 3, 4, 2, 5, 3, 6, 4];
  const config = { nKnots: 1, fourierOrder: 0, period: 52, maxLag: 1 };
  const model = { kpi, controls: [], channels: [{ name: "a", variable: "media", effect: "roi", spend, media: spend, frequency: null }], periodsPerYear: 52, config };
  const { mode } = (await call("quickResults", { model })).value;
  const run = { model, chains: [{ draws: Float64Array.from([...mode, ...mode]), divergent: 0 }], mediators: [] };
  const plan = { horizon: 1, controls: [], media: [[1]], frequency: null, actual: [9], segments: [{ first: 0, days: 1 }], seed: 1 };
  const curve = { ...run, periods: [0, 1], multipliers: [1] };
  const window = { start: 500, length: 7, declared: [{ first: 0, days: 3 }], periodsPerYear: 365.25 };
  const label = { nTimes: 730, periodsPerYear: 365.25, checks: [{ q05: 0.9, q95: 1.1 }], kpiLike: false };
  // An accepted message of each operation, and the arguments that make it one to refuse.
  const cases: [string, object, object[]][] = [
    ["seasonOverlaps", { kpi, variables: [spend], periodsPerYear: 52, recorded: null }, [{ kpi: 1 }, { variables: null }, { variables: [[1, 2]] }]],
    ["controlCorrelations", { kpi, controls: [spend], recorded: null }, [{ kpi: 1 }, { controls: null }, { controls: [[1, 2]] }]],
    ["nextMoves", { ...run, plans: [plan] }, [{ plans: plan }]],
    ["eventEffect", { ...run, plan }, [{ plan: null }, { plan: { ...plan, segments: 1 } }, { plan: { ...plan, actual: null } }]],
    ["spans", { ...run, spans: [{ first: 0, periods: 2 }] }, [{ spans: 3 }, { spans: [[0, 2]] }]],
    ["periodCurves", curve, [{ periods: 1 }, { periods: [0.5] }, { periods: new Array(kpi.length + 1).fill(0) }, { multipliers: [NaN] }, { multipliers: new Array(MAX_MULTIPLIERS + 1).fill(1) }]],
    ["reallocate", { ...run, options: { periods: [0, 1] } }, [{ options: { periods: 1 } }, { options: { periods: [0.5] } }]],
    ["periodTotals", { ...run, sets: [[0, 1], [2]], multipliers: [1] }, [{ sets: null }, { sets: [0, 1] }, { sets: [[0], [0.5]] }, { multipliers: [NaN] }]],
    ["periodTrial", curve, [{ periods: null }, { multipliers: ["1"] }]],
    ["eventPace", { series: [spend], start: 5 }, [{ series: spend }, { series: null }]],
    ["checkWindows", window, [{ declared: null }, { declared: [[0, 3]] }]],
    ["eventLabel", label, [{ checks: 1 }, { checks: [[1, 2]] }]],
  ];
  for (const [op, accepted, refused] of cases) {
    assert.equal((await call(op, accepted)).error, undefined, op);
    for (const changed of refused) {
      const { error } = await call(op, { ...accepted, ...changed });
      assert.equal(error?.name, "TypeError", `${op} ${JSON.stringify(changed)}`);
      assert.ok(error.message.startsWith(`${op}: `), error.message);
    }
  }
});

test("the results per geo are of a geo model, over a span of its periods", async () => {
  const rows = [[1, 2, 1, 3, 4, 2, 5, 3, 6, 4], [2, 1, 3, 1, 2, 5, 1, 4, 2, 3]];
  const channels = [{ name: "a", variable: "media", effect: "roi", spend: rows, media: rows, frequency: null }];
  const model = { kpi: [[3, 5, 4, 6, 8, 7, 9, 8, 11, 10], [4, 3, 6, 5, 6, 9, 7, 10, 9, 10]], population: [2, 1], controls: [], channels, periodsPerYear: 52, config: { nKnots: 1, fourierOrder: 0, period: 52, maxLag: 1 } };
  const { mode } = (await call("quickResults", { model })).value;
  const run = { model, chains: [{ draws: Float64Array.from([...mode, ...mode]), divergent: 0 }], mediators: [] };
  const { value } = await call("geoResults", { ...run, span: { first: 2, periods: 3 } });
  assert.deepEqual(value.map((geo: any) => [geo.kpi, geo.channels[0].spend, geo.channels[0].cap, geo.own]), [[18, 8, "medium", []], [17, 6, "medium", []]]);
  for (const span of [null, [2, 3], { first: 2 }]) assert.match((await call("geoResults", { ...run, span })).error.message, /^geoResults: the span/);
  assert.equal((await call("geoResults", { ...run, span: { first: 8, periods: 3 } })).error.code, "plan");
  const national = { ...model, population: undefined, kpi: model.kpi[0], channels: [{ ...channels[0], spend: rows[0], media: rows[0] }] };
  const nationalMode = (await call("quickResults", { model: national })).value.mode;
  const { error } = await call("geoResults", { model: national, chains: [{ draws: Float64Array.from([...nationalMode, ...nationalMode]), divergent: 0 }], mediators: [], span: { first: 0, periods: 2 } });
  assert.deepEqual([error.name, error.message], ["TypeError", "geoResults: the model is not one of geos"]);
});

test("a geo model without the population of each geo is refused", async () => {
  const geo = { kpi: [[1, 2], [3, 4]], controls: [], channels: [], periodsPerYear: 52 };
  for (const population of [undefined, ["1", "2"]]) {
    const { error } = await call("quick", { model: { ...geo, population } });
    assert.deepEqual([error.name, error.message], ["TypeError", "a geo model has the population of each geo"]);
  }
});

test("the checks of the data refuse flags of another length", async () => {
  const kpi = [3, 5, 4, 6];
  for (const [op, series] of [["recurringPeaks", { kpi }], ["calendarShares", { series: [kpi] }], ["seasonOverlaps", { kpi, variables: [kpi] }], ["controlCorrelations", { kpi, controls: [kpi] }]] as const) {
    assert.equal((await call(op, { ...series, periodsPerYear: 2, recorded: [true, true, false, true] })).error, undefined, op);
    assert.equal((await call(op, { ...series, periodsPerYear: 2, recorded: [true] })).error.name, "RangeError", op);
  }
});

test("a holdout leaves out the periods from a recorded one, and its fit is recorded.json's over those with a record", async () => {
  const { recorded, fit } = readGolden("recorded.json");
  const { holdout: want } = fit.weekly_mixed;
  const d = readDescribed("weekly_mixed", readGolden("channels.json").weekly_mixed);
  const channels = d.channels.map((c: object, i: number) => ({ ...c, name: `${i}`, spend: d.spend[i], media: d.media[i], frequency: d.frequency[i] }));
  const model = { kpi: d.kpi, recorded, controls: d.controls, channels, periodsPerYear: WEEKS_PER_YEAR, config: fixtureConfig(d.kpi.length, WEEKS_PER_YEAR), kpiValue: d.kpi_value };
  const { value: holdout } = await call("holdout", { model });
  assert.equal(holdout.length, want.length);
  assert.deepEqual(holdout.model.recorded, recorded.slice(0, -want.length));
  const { value } = await call("holdoutFit", { model, holdout, chains: [{ draws: Float64Array.from(want.draws.flat()), divergent: 0 }], mediators: [] });
  assert.ok(want.fitted.every((v: number, h: number) => Math.abs(value.fitted[h] - v) <= 1e-9 * Math.abs(v)));
  assert.ok(Math.abs(value.metrics.wmape - want.metrics.wmape) <= 1e-9);
  assert.equal(value.metrics.mapeExcluded, want.metrics.mape_excluded);
  // A holdout of a model of other periods.
  const { error } = await call("holdoutFit", { model, holdout: { ...holdout, length: holdout.length - 1 }, chains: [], mediators: [] });
  assert.equal(error.name, "RangeError");
  // Without a record in the periods left there is no model to compare.
  assert.equal((await call("holdout", { model: { ...model, recorded: recorded.map((_: boolean, t: number) => t === recorded.length - 1) } })).value, null);
});

test("columns are read by name or position from rows as from a file, and a name none or several have is refused", async () => {
  const rows = [{ date: "2026-01-05", campaign: "a", cost: 1.5 }, { date: new Date("2026-01-12"), campaign: "b", cost: null }, { date: "2026-01-19", campaign: "a", cost: "1,200円" }];
  assert.deepEqual((await call("readRows", { bytes: bytesOfRows(rows), preview: 1 })).value, { header: ["date", "campaign", "cost"], preview: [["2026-01-05", "a", "1.5"]] });
  const { value: dates } = await call("readDates", { column: "date" });
  assert.deepEqual([dates.days, dates.granularity], [[20458, 20465, 20472], "week"]);
  const { value: cost } = await call("readNumbers", { column: "cost" });
  assert.deepEqual([[...cost.values], cost.badCount], [[1.5, NaN, 1200], 0]);
  const values = [...cost.values];
  const both = async (op: string, byName: object, byPlace: object) => {
    const named = await call(op, byName);
    assert.equal(named.error, undefined, op);
    assert.deepEqual(named, await call(op, byPlace), op);
  };
  await both("split", { column: "campaign", days: dates.days, values }, { column: 1, days: dates.days, values });
  await both("splitValues", { column: "campaign", values }, { column: 1, values });
  await both("readGeos", { column: "campaign" }, { column: 1 });
  const long = { days: dates.days, values, groups: [] };
  await both("splitGeos", { column: "campaign", geoColumn: "date", ...long }, { column: 1, geoColumn: 0, ...long });
  const refusal = async (column: unknown) => {
    const { error } = await call("readNumbers", { column });
    assert.equal(error?.name, "RangeError", String(column));
    return error.message;
  };
  assert.equal(await refusal("spend"), 'mbt-mmm: no column is named "spend"');
  for (const column of [undefined, null, NaN, 1.5, -1, 3, 2 ** 32 + 1]) assert.equal(await refusal(column), `mbt-mmm: a column is a name or a position from 0 to 2, not ${column}`);
  await call("readCsv", { bytes: new TextEncoder().encode("a,a\n1,2\n") });
  assert.match(await refusal("a"), /several columns are named "a"/);
  assert.match(await refusal("cost"), /no column is named/);
  // A read that fails, and dropCsv, leave nothing to read.
  for (const [op, args] of [["readCsv", { bytes: Uint8Array.of(0xff), encoding: "utf-8" }], ["readRows", { bytes: new Uint8Array() }], ["dropCsv", {}]] as const) {
    await call("readRows", { bytes: bytesOfRows(rows) });
    assert.equal((await call(op, args)).error === undefined, op === "dropCsv");
    for (const column of ["cost", 0]) assert.match(await refusal(column), /no file or rows are held/);
  }
});

test("a preview is a number of rows or every one, and another is refused before the file is read", async () => {
  const bytes = new TextEncoder().encode("a\n1\n2\n3\n");
  for (const [preview, rows] of [[0, 0], [2, 2], [9, 3], [Infinity, 3], [undefined, 3]]) {
    const { value } = await call("readCsv", { bytes, preview });
    assert.deepEqual([value.header, value.preview.length], [["a"], rows], String(preview));
  }
  for (const preview of [-1, 0.5, NaN, 2 ** 31, "2"]) assert.equal((await call("readCsv", { bytes, preview })).error?.name, "RangeError", String(preview));
});

test("a spec may leave out what it does not use, and text or a day that is not whole is refused where it stands", async () => {
  const days = Array.from({ length: 60 }, (_, i) => 20458 + 7 * i);
  const source = (name: string, role: string, values: unknown[] = days.map((_, i) => 1 + ((i * 7) % 5))) => ({ name, role, granularity: "week", days, values });
  const sources = [source("kpi", "kpi"), source("tv", "spend"), source("price", "control"), source("visits", "mediator")];
  const short = { sources, channels: [{ name: "tv", spend: ["tv"] }], controls: [{ source: "price" }], mediators: [{ source: "visits" }] };
  const full = {
    sources,
    channels: [{ name: "tv", spend: ["tv"], media: [], reach: null, frequency: null, kind: "other", outcome: false }],
    controls: [{ source: "price", mean: false, searchVolume: false }],
    mediators: [{ source: "visits", movedBy: null }],
    intervals: [],
    kpiOutcome: false,
  };
  const made = await call("prepare", { spec: short });
  assert.equal(made.error, undefined);
  assert.deepEqual(made, await call("prepare", { spec: full }));
  assert.deepEqual((await call("prepareGeo", { spec: short })).value.table, made.value);
  const [alone] = sources;
  const bare = await call("prepare", { spec: { sources: [alone] } });
  assert.equal(bare.error, undefined);
  assert.deepEqual(bare, await call("prepare", { spec: { ...full, sources: [alone], channels: [], controls: [], mediators: [] } }));
  const refused = async (changed: object) => (await call("prepare", { spec: { ...short, sources: [{ ...sources[0], ...changed }, ...sources.slice(1)] } })).error;
  const text = await refused({ values: ["1", ...sources[0].values.slice(1)] });
  assert.deepEqual([text.name, text.message], ["TypeError", 'the source "kpi": value 1 is "1", not a number: read text with readNumbers']);
  assert.match((await refused({ values: [3n, ...sources[0].values.slice(1)] })).message, /^the source "kpi": value 1 is 3, /);
  for (const day of ["2026-01-05", 20458.5, null, NaN, Date.UTC(2026, 0, 5), 20458 + 2 ** 32]) assert.match((await refused({ days: [day, ...days.slice(1)] })).message, /^the source "kpi": day 1 is /);
  const sale = (first: unknown, last: unknown) => call("prepare", { spec: { ...short, intervals: [{ name: "sale", ranges: [{ first, last }] }] } });
  assert.equal((await sale(days[1], days[2])).error, undefined);
  for (const [first, last, day] of [["2026-02-02", days[2], '1 is "2026-02-02"'], [days[1], undefined, "2 is undefined"]]) {
    assert.equal((await sale(first, last)).error.message, `the interval "sale": day ${day}, not a number of days since 1970-01-01`);
  }
  await call("readRows", { bytes: bytesOfRows([{ a: "x" }]) });
  assert.equal((await call("splitValues", { column: 0, values: ["3"] })).error.name, "TypeError");
  assert.equal((await call("split", { column: 0, days: ["2026-01-05"], values: [1] })).error.name, "TypeError");
});
