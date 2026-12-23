// The types of engine.mjs for TypeScript (npm/). Values the worker passes through untouched are
// `unknown`; the npm package gives them their types.

type Exports = WebAssembly.Exports;
type Series = ArrayLike<number>;
type Pair = [number, number];

export interface Summary {
  mean: number;
  q05: number;
  q50: number;
  q95: number;
}

export interface ChainDraws {
  draws: Float64Array;
  divergent: number;
}

export interface PlanValues {
  horizon: number;
  controls: (Series | null)[];
  media: Series[];
  frequency?: (Series | null)[] | null;
}

export interface Config {
  n_knots: number;
  fourier_order: number;
  period: number;
  max_lag: number;
  season_sd?: number;
  season_power?: number;
  group_rho?: number;
  first_weekday?: number;
}

export interface PriorValues {
  roi_mu: number;
  roi_sd: number;
  share_a: number;
  share_b: number;
  alpha_a: number;
  alpha_b: number;
  ec_mu: number;
  ec_sd: number;
  slope_mu: number;
  slope_sd: number;
}

export interface ChannelValues<S> {
  variable: string;
  effect: string;
  spend: S;
  media: S;
  frequency: S | null;
  mediaHistory?: S;
  frequencyHistory?: S | null;
  priors?: PriorValues;
  flags?: readonly string[];
  group?: number;
}

export interface ModelValues {
  kpi: Series;
  controls: Series[];
  channels: ChannelValues<Series>[];
  periodsPerYear: number;
  config?: Config;
  kpiValue?: number;
  firstWeekday?: number;
}

// A series of a geo model: one of `T` values that every geo reads (national), or one per geo.
export type GeoSeries = Series | Series[];

export interface GeoModelValues {
  kpi: Series[];
  population: Series;
  controls: GeoSeries[];
  controlsPerCapita?: boolean[];
  channels: ChannelValues<GeoSeries>[];
  periodsPerYear: number;
  config?: Config;
  kpiValue?: number;
  firstWeekday?: number;
}

export const LEVELS: readonly string[];
export const FLAGS: readonly string[];
export const INPUT_FLAGS: readonly string[];
export const NATIONAL_ONLY: string;
export const NEXT_MOVE_FLAGS: readonly string[];
export const EVENT_FLAGS: readonly string[];
export const ROLES: readonly string[];
export const GRANULARITIES: readonly string[];
export const PRIOR_KEYS: readonly string[];
export const CSV_PREVIEW_ROWS: number;

export class EngineError extends Error {
  constructor(code: string, detail?: unknown);
  readonly code: string;
  readonly detail: unknown;
}

export function defaultPriors(e: Exports, variable: string): PriorValues;
export function priorSteps(e: Exports): unknown;
export function roiPriorFromRange(e: Exports, low: number, high: number): unknown;
export function roiPriorFromEstimate(e: Exports, estimate: number, standardError: number): unknown;
export function paidTotalPrior(e: Exports, kpiTotal: number, spendTotals: number[]): unknown;
export function roiPriorReading(e: Exports, prior: { roi_mu: number; roi_sd: number }, value?: number): unknown;
export function defaultConfig(e: Exports, nTimes: number, periodsPerYear: number): Config;
export function recurringPeaks(e: Exports, kpi: Series, periodsPerYear: number): unknown;
export function controlCorrelations(e: Exports, kpi: number[], controls: number[][]): unknown;
export function calendarShare(e: Exports, series: Series, periodsPerYear: number): number;
export function isPerGeo(series: GeoSeries): series is Series[];
export function rowsOf(series: GeoSeries): Series[];
export function build(e: Exports, model: ModelValues): number;
export function buildGeo(e: Exports, model: GeoModelValues): number;
export function quick(e: Exports): Float64Array;
export function chain(
  e: Exports,
  settings: { seed: number; chain: number; warmup: number; draws: number; targetAccept: number },
  progress?: (done: number, total: number) => void,
  step?: number,
): ChainDraws & { step: number };
export function flagWord(flags: string[]): number;
export function pool(e: Exports, chains: ChainDraws[]): void;
export function summarise(
  e: Exports,
  chains: ChainDraws[],
  multipliers: number[],
  T: number,
  C: number,
): { channels: { name?: string; contribution: Summary; roi: Summary; share: Summary }[]; layers?: unknown };
export function layers(e: Exports, groupOf: number[], C: number): unknown;
export function readCsv(e: Exports, utf8: Uint8Array, delimiter?: string | null, preview?: number): object;
export function readNumbers(e: Exports, column: number): { values: Float64Array; bad_count: number; bad_rows: number[] };
export function dropCsv(e: Exports): void;
export function readDates(e: Exports, column: number): unknown;
export function split(e: Exports, column: number, days: number[], values: (number | null)[], groups?: [string, string][]): unknown;
export function splitValues(e: Exports, column: number, values: (number | null)[]): unknown;
export function packSpec(spec: unknown): Uint8Array;
export function unpackPrepared(bytes: Uint8Array): unknown;
export function prepare(e: Exports, spec: unknown): unknown;
// The geo of each row of a source, as an index into the geos its file names.
export interface GeoColumn {
  names: string[];
  index: number[];
}

export function readGeos(e: Exports, column: number): GeoColumn;
export function splitGeos(
  e: Exports,
  column: number,
  geoColumn: number,
  days: number[],
  values: (number | null)[],
  groups?: [string, string][],
): { names: string[]; series: { days: number[]; geos: GeoColumn; values: number[] }[] };
export function packGeoSpec(spec: unknown): Uint8Array;
// The table of a geo model has its series as `GeoModelValues` takes them; `geos` is empty for a
// national table.
export interface PreparedGeo {
  geos: string[];
  population: number[];
  ignored_population: string[];
  ignored_population_count: number;
  absent_geos: { source: string; geos: string[] }[];
  table: unknown;
}
export function prepareGeo(e: Exports, spec: unknown): PreparedGeo;
export function limits(e: Exports): Record<string, number>;
export function defaultReallocation(e: Exports): { range: number; steps: number };
export function reallocate(
  e: Exports,
  C: number,
  options?: { budget?: number | null; lower?: number[] | null; upper?: number[] | null; steps?: number | null },
): { channels: { name?: string }[] };
// The plan of a geo model is the country's: one series per channel, a control per geo at null.
export function forecast(e: Exports, K: number, C: number, plan: PlanValues & { noiseSeed?: number | null }): { expected: Summary[] };
// `nextMove` and `eventEffect` take a national model only.
export function nextMove(e: Exports, K: number, C: number, plan: PlanValues & { seed: number }): unknown;
export function eventEffect(e: Exports, K: number, C: number, plan: PlanValues & { actual: Series; segments: Pair[]; seed: number }): unknown;
export function eventPace(e: Exports, series: Series, start: number): number;
export function checkWindows(e: Exports, start: number, length: number, declared: Pair[], periodsPerYear: number): number[];
export function eventLabel(e: Exports, nTimes: number, periodsPerYear: number, checks: Pair[], kpiLike?: boolean): unknown;
export function spans(e: Exports, C: number, spans: Pair[]): unknown;
export function periodCurves(e: Exports, periods: number[], multipliers: number[]): unknown;
export function periodTrial(e: Exports, periods: number[], multipliers: number[]): unknown;
export function fit(e: Exports, T: number): { fitted: Float64Array; metrics: unknown };
export function fitMetrics(e: Exports, actual: Series, fitted: Series): unknown;
export function heldOut(e: Exports, actual: Pick<ModelValues, "kpi" | "controls" | "channels"> | Pick<GeoModelValues, "kpi" | "controls" | "channels">): Float64Array<ArrayBuffer>;
export function holdoutLength(e: Exports, nTimes: number): number;
