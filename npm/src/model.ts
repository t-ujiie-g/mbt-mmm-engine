// Models from prepared tables, cut to periods, and as the worker takes them: plain arrays.
import { isoMonth, weekdayOf } from "./days.ts";
import { isGeoTable, isPerGeo, mapRows, nationalFrequency, nationalSeries, periodsOf } from "./geo.ts";
import type { AnyModel, GeoModel, GeoSeries, Level, Model, Plan, PreparedGeoTable, PreparedTable, Run, Span } from "./types.ts";

/** The months of a prepared table as spans, in order: a week falls in the month of its Monday. */
export function monthSpans(table: Pick<PreparedTable, "starts">): Span[] {
  const out: Span[] = [];
  table.starts.forEach((day, t) => {
    const name = isoMonth(day);
    const last = out.at(-1);
    if (last !== undefined && last.name === name) last.periods++;
    else out.push({ name, first: t, periods: 1 });
  });
  return out;
}

/** The model of a prepared table, every channel with the defaults of MODEL.md; a table of days with the weekday of its first day. */
export function modelOf(table: PreparedTable, options?: { kpiValue?: number }): Model;
export function modelOf(table: PreparedGeoTable, options?: { kpiValue?: number }): GeoModel;
export function modelOf(table: PreparedTable | PreparedGeoTable, options?: { kpiValue?: number }): AnyModel;
export function modelOf(table: PreparedTable | PreparedGeoTable, options: { kpiValue?: number } = {}): AnyModel {
  const model = {
    kpi: table.kpi,
    controls: table.controls.map((c) => c.values),
    channels: table.channels.map((c) => ({
      name: c.name,
      variable: c.variable,
      effect: c.effect,
      spend: c.spend,
      media: c.media,
      frequency: c.frequency,
      mediaHistory: c.media_history,
      frequencyHistory: c.frequency_history,
      flags: [...c.flags],
    })),
    periodsPerYear: table.periods_per_year,
    kpiValue: options.kpiValue,
    ...(table.period === "day" && table.starts.length > 0 ? { firstWeekday: weekdayOf(table.starts[0]) } : {}),
  };
  return (isGeoTable(table) ? { ...model, population: table.population } : model) as AnyModel;
}

/**
 * The periods of `model` from `from` up to `to` (excluded), or to its end without `to`, as plain
 * arrays; the media before the KPI stays with the first period.
 */
export function sliceModel<M extends AnyModel>(model: M, from: number, to?: number): M {
  const slice = (series: GeoSeries) => mapRows(series, (row) => Array.from(row).slice(from, to));
  const history = (series: GeoSeries | null | undefined) => (from > 0 || !series ? undefined : mapRows(series, (row) => Array.from(row)));
  return {
    ...model,
    kpi: slice(model.kpi),
    controls: model.controls.map(slice),
    channels: model.channels.map((c) => ({
      ...c,
      spend: slice(c.spend),
      media: slice(c.media),
      frequency: c.frequency === null ? null : slice(c.frequency),
      mediaHistory: history(c.mediaHistory),
      frequencyHistory: history(c.frequencyHistory),
    })),
  };
}

/** `model` with plain arrays, for a message. */
export const plain = <M extends AnyModel>(model: M): M => sliceModel(model, 0);

/**
 * The periods of `model` as the plan of a forecast, that of the country for a geo model, which
 * leaves a control with a row per geo at its mean (MODEL.md "Results of a geo model").
 */
export function actualPlan(model: AnyModel) {
  return {
    horizon: periodsOf(model),
    controls: model.controls.map((c: GeoSeries) => (isPerGeo(c) ? null : Array.from(c))),
    media: model.channels.map((c) => nationalSeries(c.media)),
    frequency: model.channels.map((c) => (c.frequency === null ? null : nationalFrequency(c.media, c.frequency))),
  };
}

/** A plan as the worker takes it: plain arrays. */
export function planMessage(plan: Omit<Plan, "noiseSeed">) {
  const series = (values: ArrayLike<number> | null) => (values === null ? null : Array.from(values));
  return {
    horizon: plan.horizon,
    controls: plan.controls.map(series),
    media: plan.media.map((values) => Array.from(values)),
    frequency: plan.frequency?.map(series) ?? null,
  };
}

/** The draws of a run's chains, for a message; the run keeps its own. */
export function chainsOf(run: Pick<Run, "chains">): { draws: Float64Array; divergent: number }[] {
  return run.chains.map((c) => ({ draws: c.draws, divergent: c.divergent }));
}

/** Each channel's label in `run`. */
export const labelsOf = (run: Pick<Run, "results">): Level[] => run.results.channels.map((c) => c.reliability.label);
