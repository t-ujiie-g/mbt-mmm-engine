// The types of what npm/ uses of engine.mjs. Values the worker passes through untouched are
// `unknown`; the npm package gives them their types.

type Exports = WebAssembly.Exports;
type Series = ArrayLike<number>;
// Whether each period has a record of the KPI, null for all of them.
type Recorded = readonly boolean[] | null;
type Days = { first: number; days: number };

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
  nKnots: number;
  fourierOrder: number;
  period: number;
  maxLag: number;
  seasonSd?: number;
  seasonPower?: number;
  groupRho?: number;
  firstWeekday?: number;
}

export interface PriorValues {
  roiMu: number;
  roiSd: number;
  shareA: number;
  shareB: number;
  alphaA: number;
  alphaB: number;
  ecMu: number;
  ecSd: number;
  slopeMu: number;
  slopeSd: number;
}

// A series of a model: one of `T` values for the country, or a row of them per geo.
export type GeoSeries = Series | Series[];

export interface ChannelValues {
  name?: string;
  variable: string;
  effect: string;
  spend: GeoSeries;
  media: GeoSeries;
  frequency: GeoSeries | null;
  mediaHistory?: GeoSeries;
  frequencyHistory?: GeoSeries | null;
  priors?: PriorValues;
  flags?: readonly string[];
  group?: number;
}

// A model, national or of geos; one of geos has a KPI per geo and `population`.
export interface ModelValues {
  kpi: GeoSeries;
  recorded?: readonly boolean[];
  population?: Series;
  controls: GeoSeries[];
  controlsPerCapita?: boolean[];
  controlsMean?: boolean[];
  channels: ChannelValues[];
  periodsPerYear: number;
  config?: Config;
  kpiValue?: number;
  firstWeekday?: number;
}

export function defaultPriors(e: Exports, variable: string): PriorValues;
export function priorSteps(e: Exports): unknown;
export function roiPriorFromRange(e: Exports, low: number, high: number): unknown;
export function roiPriorFromEstimate(e: Exports, estimate: number, standardError: number): unknown;
export function paidTotalPrior(e: Exports, kpiTotal: number, spendTotals: number[]): unknown;
export function roiPriorReading(e: Exports, prior: { roiMu: number; roiSd: number }, value?: number): unknown;
export function defaultConfig(e: Exports, nTimes: number, periodsPerYear: number): Config;
export function configOf(e: Exports, model: ModelValues, T: number): Config;
export function recurringPeaks(e: Exports, kpi: Series, periodsPerYear: number, recorded?: Recorded): unknown;
export function controlCorrelations(e: Exports, kpi: number[], controls: number[][], recorded?: Recorded): unknown;
export function calendarShare(e: Exports, series: Series, periodsPerYear: number, recorded?: Recorded): number;
export function seasonOverlaps(e: Exports, kpi: number[], variables: number[][], periodsPerYear: number, recorded?: Recorded): unknown;
export function isPerGeo(series: GeoSeries): series is Series[];
export function rowsOf(series: GeoSeries): Series[];
export function build(e: Exports, model: ModelValues): number;
export function quick(e: Exports): Float64Array;
export function chain(
  e: Exports,
  settings: { seed: number; chain: number; warmup: number; draws: number; targetAccept: number },
  progress?: (done: number, total: number) => void,
  step?: number,
): ChainDraws & { step: number };
export function pool(e: Exports, chains: ChainDraws[]): void;
export function poolRun(e: Exports, model: ModelValues, chains: ChainDraws[], mediators?: { model: ModelValues; chains: ChainDraws[]; movedBy: number[] }[]): void;
export function summarise(
  e: Exports,
  chains: ChainDraws[],
  multipliers: number[],
  T: number,
  C: number,
  J?: number,
): { channels: { name?: string; contribution: Summary; roi: Summary; share: Summary }[]; mediators: { name?: string }[]; layers?: unknown };
export function layers(e: Exports, groupOf: number[], C: number): unknown;
export function defaultReallocation(e: Exports): { range: number; steps: number };
export function reallocate(
  e: Exports,
  C: number,
  options?: { budget?: number | null; lower?: number[] | null; upper?: number[] | null; steps?: number | null; periods?: number[] | null },
): { channels: { name?: string }[] };
// The plan of a geo model is the country's: one series per channel, a control per geo at null.
export function forecast(e: Exports, K: number, C: number, plan: PlanValues & { noiseSeed?: number | null }, J?: number): { expected: Summary[] };
// `eventEffect` takes a national model only, and `nextMove` a geo model with `rows` and without mediators.
export function nextMove(e: Exports, K: number, C: number, plan: Omit<PlanValues, "media" | "frequency"> & { media: GeoSeries[]; frequency?: (GeoSeries | null)[] | null; seed: number }, J?: number, rows?: number[] | null): unknown;
export function eventEffect(e: Exports, K: number, C: number, plan: PlanValues & { actual: Series; segments: Days[]; seed: number }): unknown;
export function eventPace(e: Exports, series: Series, start: number): number;
export function checkWindows(e: Exports, start: number, length: number, declared: Days[], periodsPerYear: number): number[];
export function eventLabel(e: Exports, nTimes: number, periodsPerYear: number, checks: Pick<Summary, "q05" | "q95">[], kpiLike?: boolean): unknown;
export function geoResults(e: Exports, G: number, C: number, span: { first: number; periods: number }, J?: number): unknown;
export function spans(e: Exports, C: number, spans: { first: number; periods: number }[], J?: number): unknown;
export function periodCurves(e: Exports, periods: number[], multipliers: number[]): unknown;
export function periodTotals(e: Exports, sets: number[][], multipliers: number[]): unknown;
export function periodTrial(e: Exports, periods: number[], multipliers: number[]): unknown;
export function fit(e: Exports, T: number): { fitted: Float64Array; metrics: unknown };
export function fitMetrics(e: Exports, actual: Series, fitted: Series): unknown;
type Happened = Pick<ModelValues, "kpi" | "controls" | "channels">;
export function heldOut(e: Exports, actual: Happened, mediators?: Happened[]): Float64Array<ArrayBuffer>;
export function holdoutLength(e: Exports, recorded: readonly boolean[]): number;
