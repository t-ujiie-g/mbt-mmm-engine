import assert from "node:assert/strict";
import { test } from "node:test";
import { buildEntry } from "../../bench/lib/harness.mjs";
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
    ["seasonOverlaps", { kpi, variables: [spend], periodsPerYear: 52 }, [{ kpi: 1 }, { variables: null }, { variables: [[1, 2]] }]],
    ["controlCorrelations", { kpi, controls: [spend] }, [{ kpi: 1 }, { controls: null }, { controls: [[1, 2]] }]],
    ["nextMoves", { ...run, plans: [plan] }, [{ plans: plan }]],
    ["eventEffect", { ...run, plan }, [{ plan: null }, { plan: { ...plan, segments: 1 } }, { plan: { ...plan, actual: null } }]],
    ["spans", { ...run, spans: [{ first: 0, periods: 2 }] }, [{ spans: 3 }, { spans: [[0, 2]] }]],
    ["periodCurves", curve, [{ periods: 1 }, { periods: [0.5] }, { periods: new Array(kpi.length + 1).fill(0) }, { multipliers: [NaN] }, { multipliers: new Array(MAX_MULTIPLIERS + 1).fill(1) }]],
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

test("a geo model without the population of each geo is refused", async () => {
  const geo = { kpi: [[1, 2], [3, 4]], controls: [], channels: [], periodsPerYear: 52 };
  for (const population of [undefined, ["1", "2"]]) {
    const { error } = await call("quick", { model: { ...geo, population } });
    assert.deepEqual([error.name, error.message], ["TypeError", "a geo model has the population of each geo"]);
  }
});
