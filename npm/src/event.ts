// The evaluation of an event (MODEL.md "Evaluation of an event"): a model fitted on the days before
// the event and on those before each check window, each read on the days that follow it.
import { CancelledError } from "./client.ts";
import { GeoModelError, isGeoModel } from "./geo.ts";
import { LIMITS } from "./limits.ts";
import { drawsOf, plain, planMessage, sliceModel } from "./model.ts";
import { EVENT_CHECK_SAMPLER, isWhole, samplerSettings } from "./settings.ts";
import type { DayRange, EventEvaluation, EventOptions, EventSegment, Model, Run, SampleOptions, Summary } from "./types.ts";

/** What evaluating an event needs of the engine: calls to its main worker, and runs of the sampler. */
interface EventEngine {
  call<T>(op: string, args: object): Promise<T>;
  sample(model: Model, options: SampleOptions): Promise<Run>;
}

/**
 * Whether a control moved with an event, from the medians of the event's multiplier as it was and
 * with the control at its usual level (MODEL.md "Evaluation of an event").
 */
export function movedWithEvent(multiplier: number, usual: number): boolean {
  if (!(multiplier > 0 && usual > 0 && Number.isFinite(multiplier) && Number.isFinite(usual))) return false;
  return Math.max(usual / multiplier, multiplier / usual) >= 1 + LIMITS.eventUsualChange;
}

type Segments = DayRange[];
type WindowPlan = { horizon: number; controls: number[][]; media: number[][]; frequency: (number[] | null)[] };

// The model fitted on the days before `start`, its run, and the plan of the `horizon` days from it.
interface Window {
  start: number;
  horizon: number;
  before: Model;
  run: Run;
  plan: WindowPlan;
  pace: (number | null)[];
}

const controlsFrom = (model: Model, start: number, horizon: number) => model.controls.map((c) => Array.from(c).slice(start, start + horizon));

// The model of the days before `start`, without the channels idle there, and the plan of the days
// from it: the controls as they are, but the `own` declared period 0 on the event's days, and each
// channel at its pace before `start`.
async function fitWindow(engine: EventEngine, model: Model, start: number, horizon: number, own: { control: number; days: number } | null, sampler: SampleOptions): Promise<Window> {
  const series = model.channels.flatMap((c) => [Array.from(c.media), c.frequency === null ? [] : Array.from(c.frequency)]);
  const found = await engine.call<number[]>("eventPace", { series, start });
  const keep = model.channels.map((c) => Array.from(c.media).slice(0, start).some((v) => v > 0));
  const before = sliceModel({ ...model, channels: model.channels.filter((_, i) => keep[i]) }, 0, start);
  const paces = model.channels.map((c, i) => ({ media: found[2 * i], frequency: c.frequency === null ? null : found[2 * i + 1] }));
  const kept = paces.filter((_, i) => keep[i]);
  const flat = (v: number) => new Array<number>(horizon).fill(v);
  const controls = controlsFrom(model, start, horizon);
  if (own !== null) controls[own.control].fill(0, 0, own.days);
  const plan = { horizon, controls, media: kept.map((p) => flat(p.media)), frequency: kept.map((p) => (p.frequency === null ? null : flat(p.frequency))) };
  const run = await engine.sample(before, sampler);
  return { start, horizon, before, run, plan, pace: paces.map((p, i) => (keep[i] ? p.media : null)) };
}

// The `segments` of a window read from its run, with `controls` in place of its plan's.
function readWindow(engine: EventEngine, model: Model, window: Window, controls: number[][], segments: Segments, seed: number): Promise<EventSegment[]> {
  const actual = Array.from(model.kpi).slice(window.start, window.start + window.horizon);
  return engine.call("eventEffect", {
    model: plain(window.before),
    ...drawsOf(window.run),
    plan: { ...planMessage(window.before, { ...window.plan, controls }), actual, segments, seed },
  });
}

// Of `columns`, the controls whose usual level changes the event's multiplier (`movedWithEvent`).
async function movedControls(engine: EventEngine, model: Model, window: Window, columns: number[], event: EventSegment, seed: number) {
  const moved: EventEvaluation["movedControls"] = [];
  if (columns.length === 0) return moved;
  const levels = await engine.call<number[]>("eventPace", { series: columns.map((k) => Array.from(model.controls[k])), start: window.start });
  for (const [j, control] of columns.entries()) {
    const usual = levels[j];
    const held = window.plan.controls.map((c, k) => (k === control ? new Array<number>(window.horizon).fill(usual) : c));
    const [{ multiplier }] = await readWindow(engine, model, window, held, [{ first: 0, days: event.days }], seed);
    if (movedWithEvent(event.multiplier.q50, multiplier.q50)) moved.push({ control, usual, multiplier });
  }
  return moved;
}

// The check windows of the event and the multiplier of each, from its own fit.
async function checkWindows(engine: EventEngine, model: Model, event: DayRange, options: EventOptions, sampler: SampleOptions) {
  const declared = options.declared ?? [];
  const starts = await engine.call<number[]>("checkWindows", { start: event.first, length: event.days, declared, periodsPerYear: LIMITS.daysPerYear });
  const checks: { first: number; days: number; multiplier: Summary }[] = [];
  for (const first of starts) {
    const window = await fitWindow(engine, model, first, event.days, null, sampler);
    const [{ multiplier }] = await readWindow(engine, model, window, window.plan.controls, [{ first: 0, days: event.days }], options.seed);
    checks.push({ first, days: event.days, multiplier });
  }
  return checks;
}

function checkEvent(model: Model, event: DayRange, after: number, own: number | null, columns: number[]): void {
  if (isGeoModel(model)) throw new GeoModelError("evaluateEvent", "prepare the files summed to the country (`country`, `daily`)");
  if (model.recorded?.includes(false)) throw new RangeError("mbt-mmm: an event is evaluated on a KPI recorded every day, and this one has periods without a record");
  if (model.periodsPerYear !== LIMITS.daysPerYear) throw new RangeError("mbt-mmm: an event is evaluated on a model of days");
  if (!isWhole(event.first, LIMITS.minPeriods) || !isWhole(event.days, 1) || !isWhole(after, 0) || event.first + event.days + after > model.kpi.length) {
    throw new RangeError(`mbt-mmm: an event of whole days within the data, after at least ${LIMITS.minPeriods} days`);
  }
  if (own !== null && !(Number.isSafeInteger(own) && own >= 0 && own < model.controls.length)) {
    throw new RangeError("mbt-mmm: the event's own period is one of the model's controls");
  }
  if (!columns.every((k) => Number.isSafeInteger(k) && k >= 0 && k < model.controls.length && k !== own)) {
    throw new RangeError("mbt-mmm: the columns are controls of the model other than the event's own period");
  }
}

/**
 * What the event of `event.days` days from day `event.first` of a model of days brought
 * (`Engine.evaluateEvent`). It reads no mediators (MODEL.md "Results of a full funnel").
 */
export async function evaluateEvent(engine: EventEngine, { mediators: _, ...model }: Model, event: DayRange, options: EventOptions): Promise<EventEvaluation> {
  const after = options.after ?? 0;
  const own = options.own ?? null;
  const columns = options.columns ?? [];
  checkEvent(model, event, after, own, columns);
  const { first, days } = event;
  const { seed, signal } = options;
  const sampler = { ...options.sampler, seed, signal };
  const checkSampler = { ...EVENT_CHECK_SAMPLER, ...options.checkSampler, seed, signal };
  // Refused here, not after the first run.
  [sampler, checkSampler].forEach(samplerSettings);
  const window = await fitWindow(engine, model, first, days + after, own === null ? null : { control: own, days }, sampler);
  const read = (controls: number[][], segments: Segments) => readWindow(engine, model, window, controls, segments, seed);
  const found = await read(window.plan.controls, after > 0 ? [{ first: 0, days }, { first: days, days: after }] : [{ first: 0, days }]);
  // The own period recurs when it has days both before the event and on it.
  const declared = own === null ? [] : Array.from(model.controls[own]);
  const recurs = declared.slice(0, first).some((v) => v !== 0) && declared.slice(first, first + days).some((v) => v !== 0);
  const againstEarlier = recurs ? (await read(controlsFrom(model, first, window.horizon), [{ first: 0, days }]))[0] : null;
  const moved = await movedControls(engine, model, window, columns, found[0], seed);
  const checks = await checkWindows(engine, model, event, options, checkSampler);
  const kpiLike = window.run.results.run.kpiLikeControls;
  const label = await engine.call<{ label: EventEvaluation["label"]; flags: EventEvaluation["flags"]; off: number }>("eventLabel", {
    nTimes: first,
    periodsPerYear: LIMITS.daysPerYear,
    checks: checks.map((c) => c.multiplier),
    kpiLike: kpiLike.length > 0,
  });
  // The reads after the last run do not end on the signal.
  if (signal?.aborted) throw new CancelledError("the evaluation was cancelled");
  return {
    daysFitted: first,
    pace: window.pace,
    event: found[0],
    after: after > 0 ? found[1] : null,
    againstEarlier,
    checks,
    label: label.label,
    flags: label.flags,
    kpiLikeControls: [...kpiLike],
    movedControls: moved,
    checksOff: label.off,
  };
}
