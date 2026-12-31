// The page's side of the worker's messages: the classes of its errors, and what cancelling a run and
// closing the engine end.
import assert from "node:assert/strict";
import { test } from "node:test";
import { CancelledError, EncodingError, Engine, EngineError, LIMITS, WorkerError } from "../src/index.ts";
import { evaluateEvent } from "../src/event.ts";

// A worker that answers a call with what `answers` has for its operation, and leaves the others waiting.
const answers = new Map<string, object>();
const workers: FakeWorker[] = [];
class FakeWorker {
  onmessage: (event: { data: object }) => void = () => {};
  onerror: (event: { message: string }) => void = () => {};
  terminated = false;
  constructor() {
    workers.push(this);
  }
  postMessage({ type, id, op }: { type: string; id: number; op: string }): void {
    const answer = type === "call" ? answers.get(op) : undefined;
    if (answer !== undefined) queueMicrotask(() => this.onmessage({ data: { type: "result", id, ...answer } }));
  }
  terminate(): void {
    this.terminated = true;
  }
}
Object.assign(globalThis, { Worker: FakeWorker, location: { href: "https://example.com/" } });

const module = new WebAssembly.Module(Uint8Array.of(0, 0x61, 0x73, 0x6d, 1, 0, 0, 0));
const start = () => Engine.start({ wasm: module, workerUrl: "worker.js" });
const MODEL = { kpi: [1, 2, 3], controls: [], channels: [], periodsPerYear: 52 };
const rejection = (promise: Promise<unknown>): Promise<any> => promise.then(() => assert.fail("resolved"), (error) => error);

test("an error of the worker reaches the page as its own class, its message as it was", async () => {
  const engine = await start();
  const cases: [object, Function, object][] = [
    [{ name: "EngineError", message: "engine: csv (no_rows)", code: "csv", detail: { kind: "no_rows", line: -1 } }, EngineError, { code: "csv", detail: { kind: "no_rows", line: -1 } }],
    [{ name: "EncodingError", message: "mbt-mmm: the file is not utf-8 text", code: null, detail: "utf-8" }, EncodingError, { encoding: "utf-8" }],
    [{ name: "RangeError", message: "out of range", code: null, detail: null }, RangeError, {}],
    [{ name: "TypeError", message: "no list", code: null, detail: null }, TypeError, {}],
  ];
  for (const [error, type, fields] of cases) {
    answers.set("priorSteps", { error });
    const found = await rejection(engine.priorSteps());
    assert.ok(found instanceof type, String(found));
    const want: Record<string, unknown> = { message: (error as Error).message, ...fields };
    for (const key of Object.keys(want)) assert.deepEqual(found[key], want[key], key);
  }
  answers.clear();
});

test("a worker that fails ends its calls with a WorkerError, and the next call has a new worker", async () => {
  const engine = await start();
  const waiting = rejection(engine.priorSteps());
  const failed = workers.at(-1)!;
  failed.onerror({ message: "not found" });
  const error = await waiting;
  assert.ok(error instanceof WorkerError && error.message === "mbt-mmm: not found");
  answers.set("priorSteps", { value: 1 });
  assert.equal(await engine.priorSteps(), 1);
  assert.notEqual(workers.at(-1), failed);
  answers.clear();
});

test("a run stops on cancel, on its signal and when the engine closes, during the summary too", async () => {
  const chain = { value: { draws: new Float64Array(3), divergent: 0, step: 1 } };
  for (const answered of [false, true]) {
    workers.length = 0;
    if (answered) answers.set("chain", chain);
    const engine = await start();
    const controller = new AbortController();
    const runs = [undefined, controller.signal, undefined].map((signal) => engine.sample(MODEL, { seed: 1, chains: 2, signal }));
    const ended = runs.map((run) => rejection(run.result));
    await new Promise((resolve) => setTimeout(resolve, 5));
    runs[0].cancel();
    controller.abort();
    engine.close();
    for (const error of await Promise.all(ended)) assert.ok(error instanceof CancelledError, String(error));
    assert.ok(workers.every((w) => w.terminated));
    assert.ok((await rejection(engine.priorSteps())) instanceof CancelledError);
    assert.ok((await rejection(engine.sample(MODEL, { seed: 1 }).result)) instanceof CancelledError);
    answers.clear();
  }
});

test("a message that cannot be sent rejects its call and leaves none waiting", async () => {
  class Refusing extends FakeWorker {
    postMessage(message: any): void {
      if (message.type === "call") structuredClone(message);
    }
  }
  Object.assign(globalThis, { Worker: Refusing });
  try {
    const engine = await start();
    const error = await rejection(engine.prepare({ sources: [], channels: () => [] } as any));
    assert.equal(error.name, "DataCloneError");
    engine.close();
  } finally {
    Object.assign(globalThis, { Worker: FakeWorker });
  }
});

test("a plan per geo of more geos times periods than the limit is refused before it is sent", async () => {
  const engine = await start();
  const model = { ...MODEL, kpi: [[1, 2], [3, 4]], population: [1, 1], channels: [], controls: [] };
  const plan = (horizon: number) => ({ horizon, controls: [], media: [] });
  answers.set("nextMoves", { value: "moves" });
  const most = LIMITS.maxGeoPlan / 2;
  const error = await rejection(engine.nextMoves(model, { chains: [] }, [plan(1), plan(most + 1)]));
  assert.ok(error instanceof RangeError && error.message.includes(String(LIMITS.maxGeoPlan)), String(error));
  assert.equal(await engine.nextMoves(model, { chains: [] }, [plan(most)]), "moves");
  answers.clear();
  engine.close();
});

test("a plan without the frequency of a channel that has one is refused, naming the channel", async () => {
  const engine = await start();
  const channel = { name: "tv", variable: "media", effect: "roi", spend: [1, 1, 1], media: [1, 1, 1], frequency: null } as const;
  const video = { ...channel, name: "video", variable: "reach_frequency", frequency: [2, 2, 2] } as const;
  const model = { ...MODEL, channels: [channel, video] };
  const run = { chains: [] };
  const plan = { horizon: 1, controls: [], media: [[1], [1]] };
  answers.set("forecast", { value: "forecast" });
  answers.set("nextMoves", { value: "moves" });
  for (const frequency of [undefined, [null, null], [null]]) {
    const errors = [await rejection(engine.forecast(model, run, { ...plan, frequency })), await rejection(engine.nextMoves(model, run, [{ ...plan, frequency, seed: 1 }]))];
    for (const error of errors) assert.ok(error instanceof RangeError && error.message.includes('no frequency for "video"'), String(error));
  }
  assert.equal(await engine.forecast(model, run, { ...plan, frequency: [null, [2]] }), "forecast");
  assert.equal(await engine.nextMoves({ ...MODEL, channels: [channel] }, run, [{ ...plan, media: [[1]], seed: 1 }]), "moves");
  answers.clear();
  engine.close();
});

test("a run cancelled by a caller who does not wait for its result is not an unhandled rejection", async () => {
  const engine = await start();
  engine.sample(MODEL, { seed: 1, chains: 1 }).cancel();
  await new Promise((resolve) => setTimeout(resolve, 5));
  engine.close();
});

test("an event whose signal aborts while its runs are read is cancelled", async () => {
  const days = Array.from({ length: 40 }, (_, t) => 1 + (t % 3));
  const model = { kpi: days, controls: [], channels: [], periodsPerYear: LIMITS.daysPerYear };
  const summary = { mean: 1, q05: 1, q50: 1, q95: 1 };
  const evaluated = (abortAt: string | null) => {
    const controller = new AbortController();
    const values: Record<string, unknown> = { eventPace: [], eventEffect: [{ first: 0, days: 2, actual: 1, baseline: summary, multiplier: summary, uplift: summary }], checkWindows: [], eventLabel: { label: "low", flags: [], off: 0 } };
    const engine = {
      call: async (op: string) => {
        if (op === abortAt) controller.abort();
        return values[op];
      },
      sample: async () => ({ chains: [], mediators: [], results: { run: { kpiLikeControls: [] } } }),
    };
    return evaluateEvent(engine as unknown as Parameters<typeof evaluateEvent>[0], model, { first: 30, days: 2 }, { seed: 1, signal: controller.signal });
  };
  assert.equal((await evaluated(null)).daysFitted, 30);
  for (const op of ["eventEffect", "eventLabel"]) {
    const error = await rejection(evaluated(op));
    assert.ok(error instanceof CancelledError && error.message === "mbt-mmm: the evaluation was cancelled", op);
  }
});

test("an event with a sampler it cannot use is refused before its first run, and its check windows fill in their own", async () => {
  const days = Array.from({ length: 40 }, (_, t) => 1 + (t % 3));
  const model = { kpi: days, controls: [], channels: [], periodsPerYear: LIMITS.daysPerYear };
  const asked: { warmup?: number; draws?: number; chains?: number }[] = [];
  const evaluated = (options: object) => {
    const effect = [{ multiplier: { mean: 1, q05: 1, q50: 1, q95: 1 } }];
    const values: Record<string, unknown> = { eventPace: [], eventEffect: effect, checkWindows: [20], eventLabel: { label: "low", flags: [], off: 0 } };
    const engine = {
      call: async (op: string) => values[op],
      sample: async (_: unknown, sampler: object) => {
        asked.push(sampler);
        return { chains: [], mediators: [], results: { run: { kpiLikeControls: [] } } };
      },
    };
    return evaluateEvent(engine as unknown as Parameters<typeof evaluateEvent>[0], model, { first: 30, days: 2 }, { seed: 1, ...options });
  };
  for (const bad of [{ checkSampler: { draws: 0 } }, { sampler: { chains: 0 } }, { seed: -1 }]) assert.ok((await rejection(evaluated(bad))) instanceof RangeError);
  assert.equal(asked.length, 0);
  await evaluated({ checkSampler: { draws: 50 } });
  assert.deepEqual([asked[1].chains, asked[1].warmup, asked[1].draws], [4, 500, 50]);
});
