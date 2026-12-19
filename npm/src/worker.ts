// The worker: one engine wasm, answering `{type: "call", id, op, ...}` with
// `{type: "result", id, value}` or `{type: "result", id, error}`, and `{type: "progress", id, done,
// total}` while a chain runs (docs/dev/FORMATS.md "Worker messages"). Unknown messages are ignored.
import * as engine from "../../engine_worker/js/engine.mjs";
import { NAME } from "./container.ts";
import { decode, type Encoding } from "./decode.ts";
import { sliceModel } from "./model.ts";
import { resultFile } from "./result.ts";
import { MAX_MULTIPLIERS } from "./settings.ts";

// The worker's own postMessage, which takes no target origin.
const post = (message: unknown, transfer: Transferable[] = []) =>
  (self as unknown as { postMessage(m: unknown, o: { transfer: Transferable[] }): void }).postMessage(message, { transfer });

type Exports = WebAssembly.Exports;
type Chains = { draws: Float64Array; divergent: number }[];
type Answer = [unknown, Transferable[]];

// The engine's exports, once the worker has loaded it.
let ready: Promise<Exports> | null = null;

// Progress is posted at most this many times a chain: a message per step would flood the page.
const PROGRESS_STEPS = 100;

const isPath = (path: unknown): path is string[] =>
  Array.isArray(path) && path.length >= 1 && path.every((n: unknown) => typeof n === "string" && NAME.test(n));

// Operations that need no engine: the store's reads and writes (FORMATS.md "On-device storage"),
// both through synchronous access handles, which WebKit reads reliably where a File it gave the
// page may fail to load. They run one at a time, as a handle locks its file.
const storeOps: Record<string, (m: any) => Promise<Answer>> = {
  // The bytes of the file at `path`, at most `limit` of them (all without a limit), or null when
  // the file or a directory on its path does not exist.
  async read(m) {
    const path = m.path;
    const limit = m.limit ?? null;
    if (!isPath(path) || !(limit === null || (Number.isSafeInteger(limit) && limit >= 0))) {
      throw new Error("a read needs a path of names and a limit");
    }
    let file: FileSystemFileHandle;
    try {
      let dir = await navigator.storage.getDirectory();
      for (const name of path.slice(0, -1)) dir = await dir.getDirectoryHandle(name);
      file = await dir.getFileHandle(path[path.length - 1]);
    } catch (error: any) {
      if (error?.name === "NotFoundError") return [null, []];
      throw error;
    }
    const handle = await (file as any).createSyncAccessHandle();
    try {
      const size = handle.getSize();
      const bytes = new Uint8Array(limit === null ? size : Math.min(size, limit));
      let at = 0;
      while (at < bytes.length) {
        const n = handle.read(bytes.subarray(at), { at });
        if (n <= 0) break;
        at += n;
      }
      const read = at === bytes.length ? bytes : bytes.slice(0, at);
      return [read, [read.buffer]];
    } finally {
      handle.close();
    }
  },
  // Writes `bytes` as the file at `path` (names under the origin private file system), creating
  // its directories, through a synchronous access handle.
  async write(m) {
    const path = m.path;
    if (!isPath(path) || !(m.bytes instanceof Uint8Array)) {
      throw new Error("a write needs a path of names and bytes");
    }
    let dir = await navigator.storage.getDirectory();
    for (const name of path.slice(0, -1)) dir = await dir.getDirectoryHandle(name, { create: true });
    const file = await dir.getFileHandle(path[path.length - 1], { create: true });
    const handle = await (file as any).createSyncAccessHandle();
    try {
      handle.truncate(0);
      handle.write(m.bytes, { at: 0 });
      handle.flush();
    } finally {
      handle.close();
    }
    return [null, []];
  },
};

const ops: Record<string, (e: Exports, m: any, id: number) => Answer> = {
  readCsv(e, m) {
    const { text, encoding } = decode(m.bytes as Uint8Array, m.encoding as Encoding | undefined);
    const file = engine.readCsv(e, new TextEncoder().encode(text), m.delimiter ?? null, m.preview ?? engine.CSV_PREVIEW_ROWS);
    return [{ ...file, encoding }, []];
  },
  readNumbers(e, m) {
    const column = engine.readNumbers(e, m.column);
    return [column, [column.values.buffer]];
  },
  readDates: (e, m) => [engine.readDates(e, m.column), []],
  split: (e, m) => [engine.split(e, m.column, m.days, m.values, m.groups ?? []), []],
  splitValues: (e, m) => [engine.splitValues(e, m.column, m.values), []],
  dropCsv(e) {
    engine.dropCsv(e);
    return [null, []];
  },
  prepare: (e, m) => [engine.prepare(e, m.spec), []],
  quick(e, m) {
    engine.build(e, m.model);
    const mode = engine.quick(e);
    return [mode, [mode.buffer]];
  },
  quickResults(e, m) {
    engine.build(e, m.model);
    const mode = engine.quick(e);
    // The mode summarised as a run of one draw: each summary is the value at the mode.
    const results = engine.summarise(e, [{ draws: mode.slice(), divergent: 0 }], [1], m.model.kpi.length, m.model.channels.length);
    const channels = results.channels.map((c, i) => ({ name: m.model.channels[i].name, contribution: c.contribution.mean, roi: c.roi.mean, share: c.share.mean }));
    return [{ mode, channels }, [mode.buffer]];
  },
  chain(e, m, id) {
    engine.build(e, m.model);
    let last = 0;
    const run = engine.chain(e, m.settings, (done, total) => {
      if (done === total || done - last >= total / PROGRESS_STEPS) {
        last = done;
        post({ type: "progress", id, done, total });
      }
    });
    return [run, [run.draws.buffer]];
  },
  summarise(e, m) {
    engine.build(e, m.model);
    const C = m.model.channels.length;
    const results = engine.summarise(e, m.chains, m.multipliers, m.model.kpi.length, C);
    results.channels.forEach((c, i) => (c.name = m.model.channels[i].name));
    results.layers = engine.layers(e, m.model.channels.map((c: { group?: number }) => c.group ?? -1), C);
    return [results, []];
  },
  defaultReallocation: (e) => [engine.defaultReallocation(e), []],
  recurringPeaks: (e, m) => [engine.recurringPeaks(e, m.kpi, m.periodsPerYear), []],
  calendarShares: (e, m) => [m.series.map((s: number[]) => engine.calendarShare(e, s, m.periodsPerYear)), []],
  controlCorrelations(e, m) {
    if (!Array.isArray(m.kpi) || !Array.isArray(m.controls) || !m.controls.every((c: unknown) => Array.isArray(c) && c.length === m.kpi.length)) {
      throw new TypeError("controlCorrelations: the controls are not series as long as the KPI");
    }
    return [engine.controlCorrelations(e, m.kpi, m.controls), []];
  },
  defaultPriors: (e, m) => [engine.defaultPriors(e, m.variable), []],
  priorSteps: (e) => [engine.priorSteps(e), []],
  roiPriorFromRange: (e, m) => [engine.roiPriorFromRange(e, m.low, m.high), []],
  roiPriorFromEstimate: (e, m) => [engine.roiPriorFromEstimate(e, m.estimate, m.standardError), []],
  roiPriorReading: (e, m) => [engine.roiPriorReading(e, m.prior, m.value), []],
  paidTotalPrior: (e, m) => [engine.paidTotalPrior(e, m.kpiTotal, m.spendTotals), []],
  resultFile: (_, m) => [resultFile(m.source, m.level), []],
  reallocate(e, m) {
    pooled(e, m.model, m.chains);
    const found = engine.reallocate(e, m.model.channels.length, m.options);
    found.channels.forEach((c, i) => (c.name = m.model.channels[i].name));
    return [found, []];
  },
  forecast(e, m) {
    pooled(e, m.model, m.chains);
    return [engine.forecast(e, m.model.controls.length, m.model.channels.length, m.plan), []];
  },
  nextMoves(e, m) {
    pooled(e, m.model, m.chains);
    if (!Array.isArray(m.plans)) throw new TypeError("nextMoves: the plans are not a list");
    return [m.plans.map((plan: engine.PlanValues & { seed: number }) => engine.nextMove(e, m.model.controls.length, m.model.channels.length, plan)), []];
  },
  eventEffect(e, m) {
    pooled(e, m.model, m.chains);
    if (typeof m.plan !== "object" || m.plan === null || !Array.isArray(m.plan.segments) || !Array.isArray(m.plan.actual)) {
      throw new TypeError("eventEffect: the plan has no segments or actual KPI");
    }
    return [engine.eventEffect(e, m.model.controls.length, m.model.channels.length, m.plan), []];
  },
  spans(e, m) {
    pooled(e, m.model, m.chains);
    if (!Array.isArray(m.spans)) throw new TypeError("spans: the spans are not a list");
    return [engine.spans(e, m.model.channels.length, m.spans), []];
  },
  periodCurves(e, m) {
    pooled(e, m.model, m.chains);
    periodSet("periodCurves", m.periods, m.multipliers, m.model.kpi.length);
    return [engine.periodCurves(e, m.periods, m.multipliers), []];
  },
  periodTrial(e, m) {
    pooled(e, m.model, m.chains);
    periodSet("periodTrial", m.periods, m.multipliers, m.model.kpi.length);
    return [engine.periodTrial(e, m.periods, m.multipliers), []];
  },
  eventPace(e, m) {
    if (!Array.isArray(m.series) || !m.series.every(Array.isArray)) throw new TypeError("eventPace: the series are not lists");
    return [m.series.map((s: number[]) => engine.eventPace(e, s, m.start)), []];
  },
  checkWindows(e, m) {
    if (!Array.isArray(m.declared) || !m.declared.every((d: unknown) => Array.isArray(d) && d.length === 2)) {
      throw new TypeError("checkWindows: the declared periods are not pairs");
    }
    return [engine.checkWindows(e, m.start, m.length, m.declared, m.periodsPerYear), []];
  },
  eventLabel(e, m) {
    if (!Array.isArray(m.checks) || !m.checks.every((c: unknown) => Array.isArray(c) && c.length === 2)) {
      throw new TypeError("eventLabel: the checks are not pairs");
    }
    return [engine.eventLabel(e, m.nTimes, m.periodsPerYear, m.checks, m.kpiLike === true), []];
  },
  fit(e, m) {
    pooled(e, m.model, m.chains);
    const found = engine.fit(e, m.model.kpi.length);
    return [found, [found.fitted.buffer]];
  },
  holdout(e, m) {
    const T = m.model.kpi.length;
    const length = engine.holdoutLength(e, T);
    const config = m.model.config ?? engine.defaultConfig(e, T, m.model.periodsPerYear);
    const model = { ...sliceModel(m.model, 0, T - length), config };
    try {
      engine.build(e, model);
    } catch (error) {
      // The earlier periods cannot make a model: there is no holdout (MODEL.md "Model comparison").
      if (error instanceof engine.EngineError && UNMODELLABLE.has(error.code)) return [null, []];
      throw error;
    }
    return [{ length, model }, []];
  },
  holdoutFit(e, m) {
    const { length, model } = m.holdout;
    pooled(e, model, m.chains);
    const T = m.model.kpi.length;
    const heldOut = sliceModel(m.model, T - length);
    const found = engine.forecast(e, heldOut.controls.length, heldOut.channels.length, {
      horizon: length,
      controls: heldOut.controls,
      media: heldOut.channels.map((c) => c.media),
      frequency: heldOut.channels.map((c) => c.frequency),
    });
    const fitted = Float64Array.from(found.expected, (s) => s.mean);
    return [{ fitted, metrics: engine.fitMetrics(e, heldOut.kpi, fitted) }, [fitted.buffer]];
  },
};

// The engine's codes for data that cannot make a model (MODEL.md "Input errors").
const UNMODELLABLE = new Set(["data", "channel", "scale", "knots"]);

// The set of periods and the multipliers of a curve or a trial, checked before they reach the
// engine: whole numbers within the `periods` of the model, finite numbers, and not too many.
function periodSet(name: string, periods: unknown, multipliers: unknown, T: number) {
  if (!Array.isArray(periods) || periods.length > T || !periods.every((p) => Number.isSafeInteger(p))) throw new TypeError(`${name}: the periods are not whole numbers within the data`);
  if (!Array.isArray(multipliers) || multipliers.length > MAX_MULTIPLIERS || !multipliers.every((m) => typeof m === "number" && Number.isFinite(m))) {
    throw new TypeError(`${name}: the multipliers are not up to ${MAX_MULTIPLIERS} finite numbers`);
  }
}

// Builds `model` and pools the draws of its chains.
function pooled(e: Exports, model: engine.ModelValues, chains: Chains) {
  engine.build(e, model);
  engine.pool(e, chains);
}

// The store's operations, chained so that each waits for the one before.
let storeQueue: Promise<unknown> = Promise.resolve();

self.onmessage = async (event: MessageEvent) => {
  const m = event.data;
  if (m?.type === "init" && m.module instanceof WebAssembly.Module && ready === null) {
    const module: WebAssembly.Module = m.module;
    ready = WebAssembly.instantiate(module, {}).then((instance) => instance.exports);
    return;
  }
  if (m?.type !== "call" || typeof m.id !== "number" || typeof m.op !== "string") return;
  const store = Object.hasOwn(storeOps, m.op);
  if (!store && !Object.hasOwn(ops, m.op)) return;
  try {
    let answer: Answer;
    if (store) {
      const run = storeQueue.then(() => storeOps[m.op](m));
      storeQueue = run.catch(() => undefined);
      answer = await run;
    }
    else {
      if (ready === null) throw new Error("the engine has not been loaded");
      answer = ops[m.op](await ready, m, m.id);
    }
    const [value, transfer] = answer;
    post({ type: "result", id: m.id, value }, transfer);
  } catch (error: any) {
    post({
      type: "result",
      id: m.id,
      error: { name: error?.name ?? "Error", message: String(error?.message ?? error), code: error?.code ?? null, detail: error?.detail ?? null },
    });
  }
};
