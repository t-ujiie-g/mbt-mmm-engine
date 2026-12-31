// The worker: one engine wasm, answering `{type: "call", id, op, ...}` with
// `{type: "result", id, value}` or `{type: "result", id, error}`, and `{type: "progress", id, done,
// total}` while a chain runs (docs/dev/FORMATS.md "Worker messages"). Unknown messages are ignored.
import { EngineError } from "../../engine_worker/js/codes.mjs";
import * as engine from "../../engine_worker/js/engine.mjs";
import * as tables from "../../engine_worker/js/table.mjs";
import { decode } from "./decode.ts";
import { funnelModels } from "./funnel.ts";
import { isGeoModel, nationalSeries, periodsOf, recordedOf, rowsOf } from "./geo.ts";
import { sliceModel } from "./model.ts";
import { MAX_MULTIPLIERS } from "./settings.ts";
import type { AnyModel, Encoding, GeoSeries } from "./types.ts";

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

// The header of the file or the rows held; empty without any.
let header: string[] = [];

// Forgets what is held, so that a read that fails leaves nothing of the one before.
function forget(e: Exports) {
  header = [];
  tables.dropCsv(e);
}

// The position of a column given by its position or its name.
function columnAt(column: unknown): number {
  if (header.length === 0) throw new RangeError("mbt-mmm: no file or rows are held to read a column of");
  if (typeof column !== "string") {
    if (Number.isInteger(column) && (column as number) >= 0 && (column as number) < header.length) return column as number;
    throw new RangeError(`mbt-mmm: a column is a name or a position from 0 to ${header.length - 1}, not ${String(column)}`);
  }
  const at = header.indexOf(column);
  if (at < 0) throw new RangeError(`mbt-mmm: no column is named "${column}"`);
  if (header.includes(column, at + 1)) throw new RangeError(`mbt-mmm: several columns are named "${column}": give its position`);
  return at;
}

const seriesLike = (kpi: unknown, others: unknown) =>
  Array.isArray(kpi) && Array.isArray(others) && others.every((s: unknown) => Array.isArray(s) && s.length === kpi.length);

const ops: Record<string, (e: Exports, m: any, id: number) => Answer> = {
  readCsv(e, m) {
    forget(e);
    const { text, encoding } = decode(m.bytes as Uint8Array, m.encoding as Encoding | undefined);
    const file = tables.readCsv(e, new TextEncoder().encode(text), m.delimiter ?? null, m.preview ?? tables.CSV_PREVIEW_ROWS);
    header = file.header;
    return [{ ...file, encoding }, []];
  },
  readRows(e, m) {
    forget(e);
    const { preview, ...read } = tables.readCsv(e, m.bytes, ",", m.preview ?? tables.CSV_PREVIEW_ROWS);
    header = read.header;
    return [{ header, preview }, []];
  },
  readNumbers(e, m) {
    const column = tables.readNumbers(e, columnAt(m.column));
    return [column, [column.values.buffer]];
  },
  readDates: (e, m) => [tables.readDates(e, columnAt(m.column)), []],
  split: (e, m) => [tables.split(e, columnAt(m.column), m.days, m.values, m.groups), []],
  splitValues: (e, m) => [tables.splitValues(e, columnAt(m.column), m.values), []],
  dropCsv(e) {
    forget(e);
    return [null, []];
  },
  prepare: (e, m) => [tables.prepare(e, m.spec), []],
  readGeos: (e, m) => [tables.readGeos(e, columnAt(m.column)), []],
  splitGeos: (e, m) => [tables.splitGeos(e, columnAt(m.column), columnAt(m.geoColumn), m.days, m.values, m.groups), []],
  prepareGeo(e, m) {
    const { geos, population, table, ...reported } = tables.prepareGeo(e, m.spec);
    // Without geos it is a national table, as `prepare` makes it.
    return [{ table: geos.length > 0 ? { ...table, geos, population } : table, ...reported }, []];
  },
  quick(e, m) {
    engine.build(e, modelsOf(e, m.model)[0]);
    const mode = engine.quick(e);
    return [mode, [mode.buffer]];
  },
  quickResults(e, m) {
    const modes = modelsOf(e, m.model).map((model) => {
      engine.build(e, model);
      return engine.quick(e);
    });
    const [mode] = modes;
    // The modes summarised as a run of one draw: each summary is the value at them.
    const [outcome, ...its] = modes.map((at) => [{ draws: at.slice(), divergent: 0 }]);
    const { results } = summaryOf(e, m.model, outcome, its, [1]);
    const channels = results.channels.map((c, i) => ({ name: m.model.channels[i].name, contribution: c.contribution.mean, roi: c.roi.mean, share: c.share.mean }));
    return [{ mode, channels }, [mode.buffer]];
  },
  chain(e, m, id) {
    engine.build(e, modelsOf(e, m.model)[m.part]);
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
    const found = summaryOf(e, m.model, m.chains, m.mediators, m.multipliers);
    return [found, []];
  },
  defaultReallocation: (e) => [engine.defaultReallocation(e), []],
  recurringPeaks: (e, m) => [engine.recurringPeaks(e, m.kpi, m.periodsPerYear, recordedIn(m, m.kpi)), []],
  calendarShares: (e, m) => [m.series.map((s: number[]) => engine.calendarShare(e, s, m.periodsPerYear, recordedIn(m, s))), []],
  seasonOverlaps(e, m) {
    if (!seriesLike(m.kpi, m.variables)) throw new TypeError("seasonOverlaps: the variables are not series as long as the KPI");
    return [engine.seasonOverlaps(e, m.kpi, m.variables, m.periodsPerYear, recordedIn(m, m.kpi)), []];
  },
  controlCorrelations(e, m) {
    if (!seriesLike(m.kpi, m.controls)) throw new TypeError("controlCorrelations: the controls are not series as long as the KPI");
    return [engine.controlCorrelations(e, m.kpi, m.controls, recordedIn(m, m.kpi)), []];
  },
  defaultPriors: (e, m) => [engine.defaultPriors(e, m.variable), []],
  priorSteps: (e) => [engine.priorSteps(e), []],
  roiPriorFromRange: (e, m) => [engine.roiPriorFromRange(e, m.low, m.high), []],
  roiPriorFromEstimate: (e, m) => [engine.roiPriorFromEstimate(e, m.estimate, m.standardError), []],
  roiPriorReading: (e, m) => [engine.roiPriorReading(e, m.prior, m.value), []],
  paidTotalPrior: (e, m) => [engine.paidTotalPrior(e, m.kpiTotal, m.spendTotals), []],
  reallocate(e, m) {
    pooled(e, m.model, m);
    if (m.options.periods != null) periodSet("reallocate", m.options.periods, [], periodsOf(m.model));
    const found = engine.reallocate(e, m.model.channels.length, m.options);
    found.channels.forEach((c, i) => (c.name = m.model.channels[i].name));
    return [found, []];
  },
  forecast(e, m) {
    pooled(e, m.model, m);
    return [engine.forecast(e, m.model.controls.length, m.model.channels.length, m.plan, m.mediators.length), []];
  },
  nextMoves(e, m) {
    pooled(e, m.model, m);
    if (!Array.isArray(m.plans)) throw new TypeError("nextMoves: the plans are not a list");
    const { controls, channels } = m.model;
    const rows = isGeoModel(m.model) ? channels.map((c: { media: GeoSeries }) => rowsOf(c.media).length) : null;
    return [m.plans.map((plan: engine.PlanValues & { seed: number }) => engine.nextMove(e, controls.length, channels.length, plan, m.mediators.length, rows)), []];
  },
  eventEffect(e, m) {
    pooled(e, m.model, m);
    if (typeof m.plan !== "object" || m.plan === null || !listOf(m.plan.segments, "first", "days") || !Array.isArray(m.plan.actual)) {
      throw new TypeError("eventEffect: the plan has no segments or actual KPI");
    }
    return [engine.eventEffect(e, m.model.controls.length, m.model.channels.length, m.plan), []];
  },
  spans(e, m) {
    pooled(e, m.model, m);
    if (!listOf(m.spans, "first", "periods")) throw new TypeError("spans: the spans have no first period or number of periods");
    return [engine.spans(e, m.model.channels.length, m.spans, m.mediators.length), []];
  },
  geoResults(e, m) {
    pooled(e, m.model, m);
    if (!isGeoModel(m.model)) throw new TypeError("geoResults: the model is not one of geos");
    if (!listOf([m.span], "first", "periods")) throw new TypeError("geoResults: the span has no first period or number of periods");
    return [engine.geoResults(e, m.model.population.length, m.model.channels.length, m.span, m.mediators.length), []];
  },
  periodCurves(e, m) {
    pooled(e, m.model, m);
    periodSet("periodCurves", m.periods, m.multipliers, periodsOf(m.model));
    return [engine.periodCurves(e, m.periods, m.multipliers), []];
  },
  periodTotals(e, m) {
    pooled(e, m.model, m);
    if (!Array.isArray(m.sets)) throw new TypeError("periodTotals: the sets are not a list");
    for (const periods of m.sets) periodSet("periodTotals", periods, m.multipliers, periodsOf(m.model));
    return [engine.periodTotals(e, m.sets, m.multipliers), []];
  },
  periodTrial(e, m) {
    pooled(e, m.model, m);
    periodSet("periodTrial", m.periods, m.multipliers, periodsOf(m.model));
    return [engine.periodTrial(e, m.periods, m.multipliers), []];
  },
  eventPace(e, m) {
    if (!Array.isArray(m.series) || !m.series.every(Array.isArray)) throw new TypeError("eventPace: the series are not lists");
    return [m.series.map((s: number[]) => engine.eventPace(e, s, m.start)), []];
  },
  checkWindows(e, m) {
    if (!listOf(m.declared, "first", "days")) throw new TypeError("checkWindows: the declared periods have no first day or number of days");
    return [engine.checkWindows(e, m.start, m.length, m.declared, m.periodsPerYear), []];
  },
  eventLabel(e, m) {
    if (!listOf(m.checks, "q05", "q95")) throw new TypeError("eventLabel: the checks are not intervals");
    return [engine.eventLabel(e, m.nTimes, m.periodsPerYear, m.checks, m.kpiLike === true), []];
  },
  fit(e, m) {
    pooled(e, m.model, m);
    const found = engine.fit(e, periodsOf(m.model));
    return [found, [found.fitted.buffer]];
  },
  holdout(e, m) {
    const T = periodsOf(m.model);
    const length = engine.holdoutLength(e, recordedOf(m.model));
    const model = { ...sliceModel(m.model, 0, T - length), config: engine.configOf(e, m.model, T) };
    try {
      for (const one of modelsOf(e, model)) engine.build(e, one);
    } catch (error) {
      // The earlier periods cannot make a model: there is no holdout (MODEL.md "Model comparison").
      if (error instanceof EngineError && UNMODELLABLE.has(error.code)) return [null, []];
      throw error;
    }
    return [{ length, model }, []];
  },
  holdoutFit(e, m) {
    const { length, model } = m.holdout;
    if (periodsOf(model) + length !== periodsOf(m.model)) throw new RangeError("mbt-mmm: the holdout is of a model of other periods");
    pooled(e, model, m);
    const actual = sliceModel(m.model as AnyModel, periodsOf(m.model) - length);
    const mediators = funnelModels(e, actual).mediators.map((one) => one.model);
    const fitted = engine.heldOut(e, actual, mediators);
    const recorded = recordedOf(actual);
    const onRecord = (series: ArrayLike<number>) => Array.from(series).filter((_, t) => recorded[t]);
    return [{ fitted, metrics: engine.fitMetrics(e, onRecord(nationalSeries(actual.kpi)), onRecord(fitted)) }, [fitted.buffer]];
  },
};

// Which periods of `series` have a record, as a check of the data was told; null for all of them.
function recordedIn({ recorded }: { recorded: boolean[] | null }, series: number[]): boolean[] | null {
  if (recorded !== null && recorded.length !== series.length) throw new RangeError("mbt-mmm: `recorded` does not have one value per period");
  return recorded;
}

// The engine's codes for data that cannot make a model (MODEL.md "Input errors").
const UNMODELLABLE = new Set(["data", "channel", "scale", "knots"]);

// Whether `value` is a list of objects with a number in each of `fields`.
const listOf = (value: unknown, ...fields: string[]) => Array.isArray(value) && value.every((v) => fields.every((f) => typeof v?.[f] === "number"));

// The set of periods and the multipliers of a curve or a trial, checked before they reach the
// engine: whole numbers within the `periods` of the model, finite numbers, and not too many.
function periodSet(name: string, periods: unknown, multipliers: unknown, T: number) {
  if (!Array.isArray(periods) || periods.length > T || !periods.every((p) => Number.isSafeInteger(p))) throw new TypeError(`${name}: the periods are not whole numbers within the data`);
  if (!Array.isArray(multipliers) || multipliers.length > MAX_MULTIPLIERS || !multipliers.every((m) => typeof m === "number" && Number.isFinite(m))) {
    throw new TypeError(`${name}: the multipliers are not up to ${MAX_MULTIPLIERS} finite numbers`);
  }
}

// The models of `model` (`funnelModels`), national or of geos. The glue checks the periods
// of each series and the geos; the engine checks the values.
function funnelOf(e: Exports, model: AnyModel) {
  if (isGeoModel(model) && !(Array.isArray(model.population) && model.population.every((p) => typeof p === "number"))) {
    throw new TypeError("a geo model has the population of each geo");
  }
  return funnelModels(e, model);
}

// The outcome model of `model`, then the model of each mediator.
function modelsOf(e: Exports, model: AnyModel) {
  const { outcome, mediators } = funnelOf(e, model);
  return [outcome, ...mediators.map((m) => m.model)];
}

// The models of `model`, each mediator's with its chains of a run, `its`.
function runOf(e: Exports, model: AnyModel, its: Chains[]) {
  const { outcome, mediators } = funnelOf(e, model);
  if (!Array.isArray(its) || its.length !== mediators.length) throw new TypeError("the run is not of this model: it has the chains of other mediators");
  return { outcome, mediators: mediators.map((m, j) => ({ ...m, chains: its[j] })) };
}

// Builds `model` and pools the draws of its chains, with those of each of its mediators.
function pooled(e: Exports, model: AnyModel, draws: { chains: Chains; mediators: Chains[] }) {
  const { outcome, mediators } = runOf(e, model, draws.mediators);
  engine.poolRun(e, outcome, draws.chains, mediators);
}

// The results of the chains of `model`, and of each mediator's model on its own.
function summaryOf(e: Exports, model: AnyModel, chains: Chains, its: Chains[], multipliers: number[]) {
  const T = periodsOf(model);
  const named = (results: ReturnType<typeof engine.summarise>, channels: { name?: string }[], groupOf: number[]) => {
    results.channels.forEach((c, i) => (c.name = channels[i].name));
    results.layers = engine.layers(e, groupOf, channels.length);
    return results;
  };
  const run = runOf(e, model, its);
  const mediators = run.mediators.map((m) => {
    engine.build(e, m.model);
    const { channels } = m.model;
    return named(engine.summarise(e, m.chains, multipliers, T, channels.length), channels, channels.map(() => -1));
  });
  engine.poolRun(e, run.outcome, [], run.mediators);
  const { channels } = model;
  const results = named(engine.summarise(e, chains, multipliers, T, channels.length, its.length), channels, channels.map((c) => c.group ?? -1));
  results.mediators.forEach((m, j) => (m.name = model.mediators![j].name));
  return { results, mediators };
}

self.onmessage = async (event: MessageEvent) => {
  const m = event.data;
  if (m?.type === "init" && m.module instanceof WebAssembly.Module && ready === null) {
    const module: WebAssembly.Module = m.module;
    ready = WebAssembly.instantiate(module, {}).then((instance) => instance.exports);
    return;
  }
  if (m?.type !== "call" || typeof m.id !== "number" || typeof m.op !== "string") return;
  if (!Object.hasOwn(ops, m.op)) return;
  try {
    if (ready === null) throw new Error("the engine has not been loaded");
    const [value, transfer] = ops[m.op](await ready, m, m.id);
    post({ type: "result", id: m.id, value }, transfer);
  } catch (error: any) {
    post({
      type: "result",
      id: m.id,
      error: { name: error?.name ?? "Error", message: String(error?.message ?? error), code: error?.code ?? null, detail: error?.detail ?? error?.encoding ?? null },
    });
  }
};
