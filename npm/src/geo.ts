// Models of several geos (MODEL.md "Geography") beside the national ones: telling the two apart, and
// the series of the country from those of the geos. Rows are geos, in the order of the table's.
import * as glue from "../../engine_worker/js/engine.mjs";
import type { AnyModel, GeoModel, GeoSeries, Model, PreparedGeoTable, PreparedTable } from "./types.ts";

/** A call that takes a national model only, given a model of geos (MODEL.md "Results of a geo model"). */
export class GeoModelError extends Error {
  /** The method of `Engine` that was called. */
  readonly call: string;
  constructor(call: string, instead: string) {
    super(`mbt-mmm: ${call} takes a national model, not a model of geos: ${instead}`);
    this.name = "GeoModelError";
    this.call = call;
  }
}

/** Whether `series` has a row per geo; one series of numbers is national. */
export const isPerGeo: (series: GeoSeries) => series is ArrayLike<number>[] = glue.isPerGeo;

/** The rows of `series`: one per geo, or the one of a national series. */
export const rowsOf: (series: GeoSeries) => ArrayLike<number>[] = glue.rowsOf;

/** Whether `model` is a model of geos: its KPI has a row per geo. */
export const isGeoModel = (model: AnyModel): model is GeoModel => isPerGeo(model.kpi);

/** Whether `table` (of `Engine.prepareGeo`) is that of a geo model rather than a national one. */
export const isGeoTable = (table: PreparedTable | PreparedGeoTable): table is PreparedGeoTable => "geos" in table;

/** The number of periods of `model`. */
export const periodsOf = (model: AnyModel): number => (isGeoModel(model) ? model.kpi[0].length : model.kpi.length);

/** Whether every period of `model` has a record of the KPI, as a model of geos must. */
export const isFullyRecorded = (model: AnyModel): boolean => !(model as Model).recorded?.includes(false);

/** Whether each period of `model` has a record of the KPI. */
export const recordedOf = (model: AnyModel): readonly boolean[] => (model as Model).recorded ?? new Array<boolean>(periodsOf(model)).fill(true);

/** `f` of each geo's row of `series`, or of the one row of a national series. */
export function mapRows(series: GeoSeries, f: (row: ArrayLike<number>) => number[]): number[] | number[][] {
  return isPerGeo(series) ? series.map(f) : f(series);
}

const addRows = (rows: ArrayLike<number>[]): number[] => Array.from(rows[0], (_, t) => rows.reduce((sum, row) => sum + row[t], 0));

/** The series of the country: `series` summed over its geos in each period, or a national series as it is. */
export const nationalSeries = (series: GeoSeries): number[] => (isPerGeo(series) ? addRows(series) : Array.from(series));

/** The average of `series` over its geos by `population` in each period, or a national series as it is. */
export function averageSeries(series: GeoSeries, population: number[]): number[] {
  if (!isPerGeo(series)) return Array.from(series);
  const people = population.reduce((a, b) => a + b, 0);
  return addRows(series.map((row, g) => Array.from(row, (x) => x * population[g]))).map((x) => x / people);
}

/**
 * The frequency of the country from the reach and the frequency of a channel: the exposures of
 * every geo over their reach, 0 in a period without reach; a national frequency as it is.
 */
export function nationalFrequency(reach: GeoSeries, frequency: GeoSeries): number[] {
  if (!isPerGeo(reach) || !isPerGeo(frequency)) return nationalSeries(frequency);
  const exposures = addRows(reach.map((row, g) => Array.from(row, (x, t) => x * frequency[g][t])));
  return nationalSeries(reach).map((x, t) => (x > 0 ? exposures[t] / x : 0));
}

/**
 * The sum of `series`: national when all of them are, else a row per geo of `population`, a national
 * one given to the geos by population as the model gives it (MODEL.md "Geography", "Scaling").
 */
export function sumOfSeries(series: GeoSeries[], population: number[]): number[] | number[][] {
  if (!series.some(isPerGeo)) return addRows(series as ArrayLike<number>[]);
  const people = population.reduce((a, b) => a + b, 0);
  return population.map((p, g) => addRows(series.map((s) => (isPerGeo(s) ? s[g] : Array.from(s, (x) => (x * p) / people)))));
}
