// The values the API takes and gives (docs/dev/FORMATS.md, docs/dev/MODEL.md). Names of
// channels, controls and sources are data from files: they travel as values, never as the keys
// of an object.

/** The granularity of a column or of the model's periods. */
export type Granularity = "day" | "week" | "month";

/** The encodings a file is read in. */
export type Encoding = "utf-8" | "utf-16le" | "utf-16be" | "shift_jis";

/** What separates the cells of a file. */
export type Delimiter = "," | "\t" | ";";

/** A file read as CSV; the worker keeps its rows for the column reads that follow. */
export interface CsvFile {
  encoding: Encoding;
  delimiter: Delimiter;
  /** Rows with the header. */
  rows: number;
  columns: number;
  /** Empty lines, which are no rows. */
  skippedLines: number;
  /** Rows with fewer cells than the header, filled with blanks. */
  paddedRows: number;
  /** Rows with empty cells beyond the header, dropped. */
  trimmedRows: number;
  header: string[];
  /** The first data rows, as text. */
  preview: string[][];
}

/** Rows given to `Engine.readRows`; the worker keeps them for the column reads that follow. */
export interface RowsRead {
  /** The names of the columns, in the order they first appear. */
  header: string[];
  /** The first rows, as text. */
  preview: string[][];
}

/** A column of what was read last: its position from 0, or its name in the header. */
export type Column = number | string;

/** The cells of a column that could not be read. */
export interface BadCells {
  badCount: number;
  /** The rows of the first of them: 0 the header, 1 the first data row. */
  badRows: number[];
}

export interface NumberColumn extends BadCells {
  /** One per data row; NaN for a blank cell or one that is not a number. */
  values: Float64Array;
}

export interface DateColumn extends BadCells {
  /** Per data row, whether its cell is a day or a month. */
  kinds: ("day" | "month")[];
  /** Days since 1970-01-01. */
  days: number[];
  /** Null when a cell is not a date or the column mixes days and months. */
  granularity: Granularity | null;
}

/** Long rows split by a column of names: one series per name, over the rows' days in order. */
export interface Split {
  names: string[];
  days: number[];
  /** Per name, its value on each of `days`. */
  series: number[][];
}

/** The distinct values of a column of names, with the total of a numeric column over each. */
export interface SplitValues {
  names: string[];
  totals: number[];
}

/** Why a file was refused (FORMATS.md "Input files"). */
export type CsvErrorKind =
  | "too_large"
  | "too_many_rows"
  | "too_many_columns"
  | "field_too_long"
  | "unclosed_quote"
  | "after_quote"
  | "extra_cells"
  | "too_many_cells"
  | "no_rows"
  | "unsupported_delimiter";

/** Why no table could be made (FORMATS.md "Data preparation", "Geography"). */
export type PrepareErrorKind =
  | "mixed_dates"
  | "duplicate_date"
  | "bad_interval"
  | "blank_split_value"
  | "too_many_split_values"
  | "no_kpi"
  | "unknown_source"
  | "bad_channel"
  | "missing_kpi"
  | "missing_control"
  | "negative"
  | "reach_without_frequency"
  | "reach_finer_than_period"
  | "reach_off_period"
  | "too_few_periods"
  | "spend_all_zero"
  | "bad_source"
  | "too_large"
  | "not_daily"
  | "missing_mediator"
  | "constant_mediator"
  | "bad_mediator"
  | "blank_geo"
  | "too_many_geos"
  | "kpi_without_geo"
  | "unknown_geo"
  | "mixed_geo_channel"
  | "bad_population"
  | "missing_population"
  | "geo_periods_differ";

/** What the engine refused (`EngineError.code`; FORMATS.md "Engine exports"): `csv` and `prepare` come with a detail. */
export type EngineErrorCode = "input" | "data" | "channel" | "scale" | "knots" | "output" | "plan" | "csv" | "prepare" | "national_per_capita";

/** Why a file was refused, and where. */
export interface CsvErrorDetail {
  kind: CsvErrorKind;
  /** The line the row concerned starts on, from 1; -1 when it is about the whole file. */
  line: number;
}

/** Why no table could be made, and of what. */
export interface PrepareErrorDetail {
  kind: PrepareErrorKind;
  /** The source, channel or declared period concerned; empty when it is about none. */
  source: string;
  /** The number of days concerned, and the first of them. */
  count: number;
  days: number[];
  /** The first of the geos concerned, when the refusal names some. */
  geos?: string[];
}

/** What a source is in the model (FORMATS.md "Column roles"). */
export type Role = "kpi" | "spend" | "media" | "reach" | "frequency" | "control" | "mediator";

/** One numeric column with the dates of its rows, and its role. */
export interface Source {
  name: string;
  role: Role;
  granularity: Granularity;
  /** The day of each row (`DateColumn.days`). */
  days: ArrayLike<number>;
  /** NaN or null for a blank. */
  values: ArrayLike<number | null>;
}

/**
 * The kinds of a channel the engine reads: `search` gives `no_search_volume` without a control of
 * the volume of search queries, `brand_search` and `retargeting` give `demand_harvesting`.
 */
export type FlaggedKind = "search" | "brand_search" | "retargeting";

/** A channel and the sources it is made of (FORMATS.md "Channels"). */
export interface ChannelSpec {
  name: string;
  /** The names of its spend sources, summed when there are several (FORMATS.md "Channels"); none when left out. */
  spend?: string[];
  /** The names of its media sources, summed when there are several; none when left out, as with a reach. */
  media?: string[];
  /** The source of its reach, for a channel measured by reach and frequency; null or left out for any other. */
  reach?: string | null;
  /** The source of its frequency; null or left out without a reach. */
  frequency?: string | null;
  /** One of `FLAGGED_KINDS`, which can give the channel a flag, or any other text, which gives none; `other` when left out. */
  kind?: FlaggedKind | (string & {});
  /** Its media is an outcome the channel reports (visits, conversions a platform counts): gives `reported_outcome`. False when left out. */
  outcome?: boolean;
}

/** A source used as a control: `mean` to average it over a period rather than sum it. What is left out is false. */
export interface ControlSpec {
  source: string;
  mean?: boolean;
  /** It is the volume of search queries, without which a channel of the kind `search` takes `no_search_volume`. */
  searchVolume?: boolean;
}

/** A source used as a mediator, a count between the advertising and the KPI (FORMATS.md "Mediators"). */
export interface MediatorSpec {
  source: string;
  /** The channels that move it; null or left out for every channel but those of brand search and retargeting. */
  movedBy?: string[] | null;
}

/** A run of days of a table of days: its first day, counted from 0, and its number of days. */
export interface DayRange {
  first: number;
  days: number;
}

/** A declared period: its name and its ranges, each from its first to its last day, both in days since 1970-01-01. */
export interface Interval {
  name: string;
  ranges: { first: number; last: number }[];
}

/** The sources of a project and what they are (FORMATS.md "Data preparation"). */
export interface Spec {
  sources: Source[];
  /** None when left out, as for the controls and the declared periods. */
  channels?: ChannelSpec[];
  controls?: ControlSpec[];
  /** Counts between the advertising and the KPI, for a full funnel; none when left out. */
  mediators?: MediatorSpec[];
  intervals?: Interval[];
  /** The KPI is a count the channels report (the platforms' conversions added up): every channel takes `reported_kpi`. False when left out. */
  kpiOutcome?: boolean;
  /** A model of days, for the evaluation of an event: every source must be daily (`not_daily` otherwise). Weeks or months when left out. */
  daily?: boolean;
}

/** What a channel's variable is (MODEL.md "Channels"). */
export type Variable = "media" | "reach_frequency";
/** What a channel's prior is put on (MODEL.md "Channels"). */
export type Effect = "roi" | "share";

/** A channel of the prepared table, one value a period, with the periods its variable and its spend disagree. */
export interface PreparedChannel {
  name: string;
  variable: Variable;
  effect: Effect;
  /** All 0 for a channel without spend. */
  spend: number[];
  /** The variable: its media, or its reach. */
  media: number[];
  /** The variable in the periods just before the first of the table, as far as the channel's files reach; empty without any. */
  mediaHistory: number[];
  frequency: number[] | null;
  /** The frequency in the periods of `mediaHistory`; null for a channel without one. */
  frequencyHistory: number[] | null;
  flags: InputFlag[];
  /** The periods with a variable above 0 and no spend, from 0. */
  deliveryWithoutSpend: number[];
  /** The reverse: spend and no variable. */
  spendWithoutDelivery: number[];
}

/** A mediator of the prepared table, one value a period, with the names of the table's channels that move it. */
export interface PreparedMediator {
  name: string;
  values: number[];
  /** Its values in the periods just before the first of the table, as `mediaHistory`. */
  history: number[];
  movedBy: string[];
}

/** The model's table: one row per period. */
export interface PreparedTable {
  period: Granularity;
  periodsPerYear: number;
  /** The first day of each period, in days since 1970-01-01. */
  starts: number[];
  kpi: number[];
  channels: PreparedChannel[];
  controls: { name: string; values: number[] }[];
  mediators: PreparedMediator[];
  /** The channels left out, whose variable is 0 in every period. */
  leftOut: string[];
  /** Per source, its days outside the periods of the table; only those above 0. */
  droppedDays: { source: string; days: number }[];
  /** The sources whose rows were spread evenly over their days to make the periods. */
  spread: string[];
  /** Per channel and role, the days two or more of the sources summed cover; only those above 0. */
  overlapDays: { channel: string; role: "spend" | "media"; days: number }[];
}

/** How a channel's variable shares the season of the KPI; the numbers are NaN below two years of data or for a constant series. */
export interface SeasonOverlap {
  /** How much of the variable repeats every year. */
  calendarShare: number;
  /** The mean correlation of the variable in one year with the KPI in another. */
  correlation: number;
  /** Whether the channel will have `seasonal_overlap`. */
  overlaps: boolean;
}

/** A period of the year in which the KPI rises every year: its first bin (`t mod floor(periodsPerYear)`) and its number of bins; a run across the turn of the year counts on through bin 0. */
export interface PeakRun {
  first: number;
  length: number;
}

/** A channel's priors, in the model's parameters (MODEL.md "Priors"). */
export interface Priors {
  /** The ROI, LogNormal(`roiMu`, `roiSd`): of a channel of effect `roi`. */
  roiMu: number;
  roiSd: number;
  /** The share of the KPI, Beta(`shareA`, `shareB`): of a channel of effect `share`. */
  shareA: number;
  shareB: number;
  /** The carryover, Beta(`alphaA`, `alphaB`). */
  alphaA: number;
  alphaB: number;
  /** The half-saturation point: for `media` Normal(`ecMu`, `ecSd`) truncated, for `reach_frequency` its excess over 0.1, LogNormal. */
  ecMu: number;
  ecSd: number;
  /** The slope of the saturation, LogNormal(`slopeMu`, `slopeSd`): of a channel of `reach_frequency`. */
  slopeMu: number;
  slopeSd: number;
}

/** A channel at the quick estimate: one point, without interval or label (MODEL.md "Quick estimate"). */
export interface QuickChannel {
  name: string;
  /** In KPI units over the modelled periods. */
  contribution: number;
  roi: number;
  share: number;
}

/** The quick estimate: the mode, unconstrained, and what it says of each channel. */
export interface QuickResults {
  mode: Float64Array;
  channels: QuickChannel[];
}

/** An ROI prior, LogNormal(`roiMu`, `roiSd`) (MODEL.md "Priors as they are asked"). */
export interface RoiPrior {
  roiMu: number;
  roiSd: number;
}

/** What a screen says of an ROI prior: its middle 90%, `low` to `high`, and the probability of an ROI above a value. */
export interface RoiPriorReading {
  low: number;
  high: number;
  above: number;
}

/** The prior of the carryover `alpha`, Beta(`alphaA`, `alphaB`). */
export interface CarryoverPrior {
  alphaA: number;
  alphaB: number;
}

/** The prior of the half-saturation point `ec` of a media channel, Normal(`ecMu`, `ecSd`) truncated. */
export interface SaturationPrior {
  ecMu: number;
  ecSd: number;
}

/**
 * The steps a screen offers for the carryover and the saturation of a media channel (MODEL.md
 * "Priors as they are asked"); `unknown` and `default` are the defaults.
 */
export interface PriorSteps {
  carryover: { unknown: CarryoverPrior; quick: CarryoverPrior; lasting: CarryoverPrior };
  saturation: { default: SaturationPrior; early: SaturationPrior; late: SaturationPrior };
}

/** The baseline and the carryover (MODEL.md "Baseline", "Defaults"); an optional field left out takes its default. */
export interface Config {
  /** The knots of the trend. */
  nKnots: number;
  /** The pairs of a sine and a cosine of the seasonality, 0 for none. */
  fourierOrder: number;
  /** The periods of a year. */
  period: number;
  /** The most periods an activity carries over. */
  maxLag: number;
  /** The prior of the seasonal pair of order `k` is Normal(0, `seasonSd` / k^`seasonPower`). */
  seasonSd?: number;
  seasonPower?: number;
  /** The prior correlation of the ROIs of a group's channels. */
  groupRho?: number;
  /** The day of the week of the first period, Monday 0 to Sunday 6; -1 for no weekday columns. */
  firstWeekday?: number;
}

/** A channel of a model. */
export interface ModelChannel {
  name: string;
  variable: Variable;
  effect: Effect;
  spend: ArrayLike<number>;
  /** The variable: its media, or its reach. */
  media: ArrayLike<number>;
  /** Null for a channel without reach and frequency. */
  frequency: ArrayLike<number> | null;
  /** The variable in the periods just before the KPI's, oldest first (MODEL.md "Media before the KPI"); none when left out. */
  mediaHistory?: ArrayLike<number>;
  /** The frequency in the periods of `mediaHistory`, for a channel of reach and frequency. */
  frequencyHistory?: ArrayLike<number> | null;
  /** The defaults of MODEL.md when left out. */
  priors?: Priors;
  /** The channel's flags from the inputs (its prepared table's), which its label takes; none when left out. */
  flags?: InputFlag[];
  /** The group the channel belongs to, a whole number from 0, for the layers of its run (MODEL.md "Layers") and the prior of its group (`Config.groupRho`); none when left out. */
  group?: number;
}

/** A mediator of a model (MODEL.md "Full funnel"). */
export interface ModelMediator {
  name: string;
  /** Its value in each period of the KPI. */
  series: ArrayLike<number>;
  /** Its values in the periods just before the KPI's, oldest first; none when left out. */
  history?: ArrayLike<number>;
  /** The channels that move it, by their places in the model's. */
  movedBy: number[];
  /**
   * Its model's channels in place of those of `movedBy`, one for each: `groupModel` sets them, since
   * only a part of a group may move it.
   */
  movers?: ModelChannel[];
  /** The priors of its line in the outcome model; those of MODEL.md when left out. */
  priors?: Priors;
}

/** What a model is built from. */
export interface Model {
  kpi: ArrayLike<number>;
  controls: ArrayLike<number>[];
  channels: ModelChannel[];
  /** What advertising moves on its way to the KPI: each adds a model of its own to the run (MODEL.md "Full funnel"). None when left out. */
  mediators?: ModelMediator[];
  periodsPerYear: number;
  /** The defaults of MODEL.md when left out. */
  config?: Config;
  /** The value of one unit of a KPI that is a count; 1 for a KPI in currency. */
  kpiValue?: number;
  /**
   * The day of the week of the first period of a model of days, Monday 0 to Sunday 6 (`modelOf` sets
   * it for a table of days): the weekday columns of its baseline when the config does not say
   * (`Config.firstWeekday`; MODEL.md "Baseline").
   */
  firstWeekday?: number;
}

/** Mean and 5%, 50% and 95% points over the draws. */
export interface Summary {
  mean: number;
  q05: number;
  q50: number;
  q95: number;
}

/** The level of a reliability label (MODEL.md "Reliability labels"). */
export type Level = "high" | "medium" | "low";

/** Why a label is lowered (MODEL.md "Reliability labels"). */
export type Flag =
  | "few_active_periods"
  | "low_variation"
  | "collinear"
  | "reported_outcome"
  | "no_search_volume"
  | "prior_dominated"
  | "wide_interval"
  | "moderate_interval"
  | "not_converged"
  | "divergent_transitions"
  | "many_divergent_transitions"
  | "seasonal_overlap"
  | "season_unchecked"
  | "small_effect"
  | "demand_harvesting"
  | "reported_kpi"
  | "negative_baseline"
  | "trades_off"
  | "kpi_like_control"
  | "no_geo_variation"
  | "kpi_like_mediator"
  | "negative_own";

/** The flags set when the data is prepared (MODEL.md "Reliability labels"). */
export type InputFlag = "reported_outcome" | "no_search_volume" | "demand_harvesting" | "reported_kpi";

/** A channel's label, why, and the measures behind the flags (MODEL.md "Reliability labels"). */
export interface Reliability {
  label: Level;
  flags: Flag[];
  /** How much of its prior's variance the data took away, near 1 when they decided its effect. */
  contraction: number;
  /** The 95% point of its effect over the 5% point. */
  intervalRatio: number;
  /** The rhat and the bulk effective sample size of its effect (MODEL.md "Diagnostics"). */
  rhat: number;
  essBulk: number;
  /** The periods in which its variable is above 0. */
  activePeriods: number;
  /** The coefficient of variation of its variable. */
  variation: number;
  /** The largest absolute correlation of its variable with another channel's, and that channel's index, -1 for none. */
  maxCorrelation: number;
  maxCorrelationWith: number;
  /** The periods per parameter of the effects and the baseline. Of a geo model, more for a channel that varies apart between the geos; `run` has the largest. */
  pointsPerEffect: number;
}

/** Something of each part of a channel's effect: the direct part, and that through each mediator, null through one it does not move. */
export interface Parts<T> {
  direct: T;
  mediators: (T | null)[];
}

/** A part of a channel's effect with its label (MODEL.md "Reliability labels of a full funnel"). */
export interface PartResults {
  contribution: Summary;
  roi: Summary;
  share: Summary;
  label: Level;
  /** Through a mediator, those of the channel in the mediator's model and those of the mediator. */
  flags: Flag[];
}

/** What a mediator brings to the KPI without the advertising (MODEL.md "Results of a full funnel"), with its label. */
export interface MediatorResults {
  name: string;
  own: Summary[];
  ownTotal: Summary;
  reliability: Reliability;
}

/** A channel's results, never without its label. With mediators they are of its total effect. */
export interface ChannelResults {
  name: string;
  /** What it brought over the periods, in the units of the KPI. */
  contribution: Summary;
  /** The value of its contribution over its spend; NaN without spend. */
  roi: Summary;
  /** Its contribution over the KPI. */
  share: Summary;
  /** The return of the last unit of its spend; NaN without spend. */
  marginalRoi: Summary;
  /** Its contribution at each of `Results.multipliers` of its spend. */
  responseCurve: Summary[];
  /** With mediators its label and flags are the total's, and what is read from the draws of one coordinate the direct part's. */
  reliability: Reliability;
  /** Null for a model without mediators. */
  parts: Parts<PartResults> | null;
}

/** The summary of a run (MODEL.md "Results"). */
export interface Results {
  multipliers: number[];
  baseline: Summary[];
  /** Channel by channel, period by period. */
  contributions: Summary[][];
  /** The share of the fitted KPI the baseline gives (MODEL.md "Results"), with what the mediators bring by themselves. */
  baselineShare: Summary;
  channels: ChannelResults[];
  /** Empty for a model without mediators. */
  mediators: MediatorResults[];
  run: {
    /** The level the amount of data allows any channel. */
    dataLevel: Level;
    pointsPerEffect: number;
    /** The divergent transitions, of `draws` draws of every chain together. */
    divergent: number;
    draws: number;
    flags: Flag[];
    /** The controls of the model, by index, that are mostly the KPI again (MODEL.md "Reliability labels", `kpi_like_control`). */
    kpiLikeControls: number[];
    /** The periods of media before the KPI the model used, 0 for none (MODEL.md "Media before the KPI"). */
    mediaHistory: number;
  };
  /** The layers of the run (MODEL.md "Layers"). */
  layers: RunLayers;
}

/** How a channel's effect moves with the other channels of its group (MODEL.md "Layers"). */
export interface TradeOff {
  /** The lowest correlation of its effect draws with another channel of its group; NaN when none. */
  correlation: number;
  /** That channel, -1 when none. */
  partner: number;
  tradesOff: boolean;
}

/** The layers of one run: the pooled ROI of each group of its channels and of all of them, and the trade-offs. */
export interface RunLayers {
  /** The pooled ROI of each group, by its number. */
  groups: Summary[];
  /** The pooled ROI of every channel, with the lowest label of the channels with spend. */
  all: { roi: Summary; label: Level };
  channels: TradeOff[];
}

/** The sampler (MODEL.md "Sampler"); the defaults are MODEL.md's. */
export interface SampleOptions {
  /** A whole number from 0 to 2^53 - 1: the same seed, data and settings give the same draws. */
  seed: number;
  chains?: number;
  warmup?: number;
  draws?: number;
  targetAccept?: number;
  /** The multipliers of the spend at which the response curves are given. */
  multipliers?: number[];
  signal?: AbortSignal;
}

/** How far the chains have got. */
export interface Progress {
  /** Transitions made by each chain, warm-up included; with mediators those of every model together. */
  done: number[];
  total: number;
}

/** One chain's draws, draw by draw, each its parameters unconstrained. */
export interface Chain {
  draws: Float64Array;
  divergent: number;
  /** The step size the warm-up settled on. */
  step: number;
}

/** The run of a mediator's own model: what moves it, in its own units. */
export interface MediatorRun {
  name: string;
  chains: Chain[];
  /** The channels are those of `ModelMediator.movedBy`; the layers have no groups. */
  results: Results;
}

/** A run of the sampler: its chains and their summary. */
export interface Run {
  chains: Chain[];
  results: Results;
  /** The runs of the mediators' models, in the order of the model's; empty without any. */
  mediators: MediatorRun[];
}

/** The draws of a run: what the calls after it read. `mediators` only for a model with some. */
export interface RunDraws {
  chains: Chain[];
  mediators?: Pick<MediatorRun, "chains">[];
}

/** A budget reallocation (MODEL.md "Budget reallocation"); the defaults are MODEL.md's. */
export interface ReallocationOptions {
  /** The total to give out, at or above 0; by default the present total. One the bounds leave out is brought to the nearer end. */
  budget?: number;
  /** Per channel, the least and the most it may spend, as multiples of its present spend scaled to the budget (Meridian's bounds); both or neither. */
  lower?: number[];
  upper?: number[];
  /** The steps the budget is given out in. */
  steps?: number;
}

/** A channel's spend before and after a reallocation, and what each gives. */
export interface ChannelReallocation {
  name: string;
  spendBefore: number;
  spendAfter: number;
  /** The steps of the budget it was given. */
  steps: number;
  contributionBefore: Summary;
  contributionAfter: Summary;
  /** NaN for a channel without spend. */
  roiAfter: Summary;
}

/** A budget reallocation's result (MODEL.md "Budget reallocation"). */
export interface Reallocation {
  /** The budget used. */
  budget: number;
  channels: ChannelReallocation[];
  totalBefore: Summary;
  totalAfter: Summary;
  /** The total after minus the total before, draw by draw. */
  uplift: Summary;
}

/** The periods after the data to forecast, in the data's units (MODEL.md "Forecast"); the country's for a geo model. */
export interface Plan {
  horizon: number;
  /** Per control its planned values, or null to assume it at its mean: always null for one with a row per geo. */
  controls: (ArrayLike<number> | null)[];
  /** Per channel its planned variable. */
  media: ArrayLike<number>[];
  /** Per channel its planned frequency, null for a channel without reach and frequency; all null when left out. */
  frequency?: (ArrayLike<number> | null)[];
  /** A whole number from 0 to 2^53 - 1: adds the observation noise to give the predicted KPI. */
  noiseSeed?: number;
}

/** A span of the periods of the data: a month, a season, the weeks of a campaign. */
export interface Span {
  /** What the span is called on the screens: `2026-01` for a month made by `monthSpans`. */
  name: string;
  /** Its first period (from 0) and its number of periods. */
  first: number;
  periods: number;
}

/** What a run says about a span of its periods (MODEL.md "Results over a span"). */
export interface SpanResults {
  span: Span;
  kpi: number;
  /** Per channel, its spend in the span. */
  spend: number[];
  baseline: Summary;
  /** What each mediator brings in the span without the advertising, with its label in the run; empty without mediators. */
  mediators: { own: Summary; label: Level }[];
  channels: {
    /** What falls in the span, the carryover of earlier spend included. */
    contribution: Summary;
    /** What the channel's activity in the span brought over the data, its carryover included. */
    activity: Summary;
    /** The contribution of its activity over its spend in the span; not a number without spend. */
    roi: Summary;
    /** The contribution in the span over the span's KPI. */
    share: Summary;
    /** The channel's label in the run: a span never says more than the whole (MODEL.md "Reliability labels"). */
    label: Level;
    /** The same of each part of its effect; null for a model without mediators. */
    parts: Parts<SpanPart> | null;
  }[];
}

/** What a part of a channel's effect did in a span, with the part's label in the run (`SpanResults`). */
export interface SpanPart {
  contribution: Summary;
  activity: Summary;
  roi: Summary;
  share: Summary;
  label: Level;
}

/** A channel's response curve over a set of periods (MODEL.md "Response curves over periods"). */
export interface PeriodCurve {
  /** The channel's index in the model. */
  channel: number;
  /** Its spend in the set: the amount at a multiplier of 1. */
  spend: number;
  /** The multiplier past which a period of the set passes the largest of the data: beyond it the curve rests on the form of the model; infinite when the channel's variable is 0 in the set. */
  boundary: number;
  /** Per multiplier asked, what the spend in the set times it brings over the same at 0. */
  curve: Summary[];
  /** Per multiplier asked, the next unit's return: the slope of the curve over the spend, in KPI value per unit of spend. */
  marginal: Summary[];
  /** The channel's label in the run, inside and outside the spend seen alike (MODEL.md "Reliability labels"). */
  label: Level;
}

/** New amounts tried over a set of periods (MODEL.md "Response curves over periods", "Trying amounts"). */
export interface PeriodTrial {
  channels: {
    /** The channel's index in the model. */
    channel: number;
    /** Its present spend in the set. */
    spend: number;
    /** The multiplier past which a period of the set passes the largest of the data. */
    boundary: number;
    /** The multiplier tried: the new amount over the present one. */
    multiplier: number;
    /** What the new amount brings over the same at 0. */
    curve: Summary;
    /** What it brings over the present amount (below 0 for less). */
    change: Summary;
    /** The next unit's return at the new amount. */
    marginal: Summary;
    /** The channel's label in the run. */
    label: Level;
  }[];
  /** The changes of the channels together, added draw by draw before they are summarised. */
  total: Summary;
  /** The present spend of those channels in the set together. */
  spend: number;
  /** The spend tried of those channels together. */
  tried: number;
}

/** What an evaluated event gives for its days, or for the days after it (MODEL.md "Evaluation of an event"). */
export interface EventSegment {
  /** The first day, counted from the first day of the event, and the number of days. */
  first: number;
  days: number;
  /** The KPI over those days. */
  actual: number;
  /** The predicted KPI over them without the event, the advertising at its pace before it. */
  baseline: Summary;
  /** Actual over baseline. */
  multiplier: Summary;
  /** Actual minus baseline: the event and the advertising above its pace together. */
  uplift: Summary;
}

/** Why the label of an evaluated event is lowered (MODEL.md "Reliability labels"). */
export type EventFlag = "short_history" | "no_check_windows" | "check_windows_off" | "check_windows_wide" | "kpi_like_control";

/** The evaluation of an event (MODEL.md "Evaluation of an event") with its label ("Reliability labels"). */
export interface EventEvaluation {
  /** The days the model was fitted on: those before the event. */
  daysFitted: number;
  /** Per channel of the table, its pace before the event; null for a channel with nothing before it, left out of the model. */
  pace: (number | null)[];
  event: EventSegment;
  /** The days after the event, when asked for. */
  after: EventSegment | null;
  /**
   * The event's days against a baseline that holds the effect of the earlier occurrences of its
   * own declared period: about what it brought over an occurrence like those. Null unless
   * `own` was given and the period has days before the event.
   */
  againstEarlier: EventSegment | null;
  /** The check windows: their first day in the table, their days and their multiplier. */
  checks: { first: number; days: number; multiplier: Summary }[];
  label: Level;
  flags: EventFlag[];
  /** The controls of the model, by index, that are mostly the KPI again over the days fitted (`kpi_like_control`). */
  kpiLikeControls: number[];
  /**
   * Of `EventOptions.columns`, the controls that moved with the event (MODEL.md "Evaluation of an
   * event"): each with its usual level and the event's multiplier with the control held there.
   */
  movedControls: { control: number; usual: number; multiplier: Summary }[];
  /** The check windows whose 90% interval lies outside 1 ± `LIMITS.eventCheckBand` (EVENT_CHECK_BAND). */
  checksOff: number;
}

/** What `Engine.evaluateEvent` takes besides the table and the event. */
export interface EventOptions {
  /** A whole number from 0 to 2^53 - 1: the seed of every run and of the predicted KPI. */
  seed: number;
  /** Days after the event to read as well (a dip when sales were brought forward); none by default. */
  after?: number;
  /** The periods the user declared, in the days of the table: check windows keep clear of them. */
  declared?: DayRange[];
  /**
   * The control of the model that is the event's own declared period, by its place in
   * `model.controls`: it is 0 on the event's days of the baseline, which is then that of the days
   * without the event. Left out, every control stands as declared.
   */
  own?: number;
  /**
   * The controls, by their places in `model.controls`, to read the event again with at their usual
   * level, to find those that moved with it (`EventEvaluation.movedControls`): the user's own
   * columns, not the declared periods. None by default.
   */
  columns?: number[];
  /** The sampler of the event's run; the default sampler when left out. */
  sampler?: Omit<SampleOptions, "seed" | "signal" | "multipliers">;
  /** The sampler of the check windows; `EVENT_CHECK_SAMPLER` when left out. */
  checkSampler?: Omit<SampleOptions, "seed" | "signal" | "multipliers">;
  signal?: AbortSignal;
}

/** The KPI forecast over a plan's periods (MODEL.md "Forecast"). */
export interface Forecast {
  /** Per control, whether it was assumed at its mean. */
  assumed: boolean[];
  baseline: Summary[];
  /** Channel by channel, period by period. */
  contributions: Summary[][];
  /** The expected KPI: the baseline and every contribution. */
  expected: Summary[];
  /** Per channel its contribution over the plan, and `uplift` that of all of them. */
  channelTotals: Summary[];
  uplift: Summary;
  expectedTotal: Summary;
  /** The KPI with the noise of a single period added; null without a noise seed. */
  predicted: Summary[] | null;
  predictedTotal: Summary | null;
  /** What each mediator brings without the advertising, period by period, and over the plan; empty without mediators. */
  own: Summary[][];
  ownTotals: Summary[];
}

/** The periods after the data whose observation a next move weighs (MODEL.md "Next move"). */
export type NextMovePlan = Omit<Plan, "noiseSeed"> & {
  /** A whole number from 0 to 2^53 - 1: the seed of the KPIs simulated for the plan. */
  seed: number;
};

/** What lowers the label of a next move (MODEL.md "Next move"). */
export type NextMoveFlag = "few_effective_draws" | "form_changes";

/** How much the interval of each channel's effect (its ROI, or its share of the KPI) would narrow if a plan's periods were observed. */
export interface NextMove {
  /** Per channel the width of the interval after over before, on the log scale; NaN when it had no width. */
  ratio: number[];
  /** The same of the direct part of each effect; null for a model without mediators. */
  directRatio: number[] | null;
  /** The median effective number of draws over the KPIs simulated, out of `draws`. */
  effectiveDraws: number;
  draws: number;
  flags: NextMoveFlag[];
  /** The highest label the flags allow: a channel's prediction takes the lower of its label and this (`nextMoveLabel`). */
  cap: Level;
}

/** How well a fitted series follows the KPI, as fractions (MODEL.md "Model comparison"). */
export interface FitMetrics {
  /** NaN for a constant KPI. */
  r2: number;
  /** The mean absolute error relative to the KPI of each period. */
  mape: number;
  /** The periods MAPE leaves out, where the KPI is 0. */
  mapeExcluded: number;
  /** The absolute errors together over the KPI together. */
  wmape: number;
}

/** How well a run fits the KPI (MODEL.md "Model comparison"). */
export interface Fit {
  /** The mean expected KPI in each period. */
  fitted: Float64Array;
  metrics: FitMetrics;
}

/** The model of the periods before those held out, with the baseline of the whole. */
export interface Holdout<M extends AnyModel = Model> {
  /** The number of last periods held out. */
  length: number;
  model: M;
}

// Geography: files with a geo column, the table made of them and a model of several geos
// (docs/dev/FORMATS.md and docs/dev/MODEL.md "Geography"). A geo is a value, never a key.

/** The geo of each data row of a file: `names[index[row]]`, `names` in the order they appear. */
export interface GeoColumn {
  names: string[];
  index: number[];
}

/** Long rows split by a column of names and a geo column: per name its rows, one per day and geo, as a source takes them. */
export interface GeoSplit {
  names: string[];
  series: { days: number[]; geos: GeoColumn; values: number[] }[];
}

/** A source of a project of geos. */
export interface GeoSource extends Source {
  /** The geo of each of its rows; null or left out for a file without a geo column, whose series is national. */
  geos?: GeoColumn | null;
}

/** The population table: the geo and the population of each of its rows, NaN or null for a blank. */
export interface Population {
  geos: string[];
  values: ArrayLike<number | null>;
}

/** The sources of a project whose files have a geo column. */
export interface GeoSpec extends Omit<Spec, "sources"> {
  sources: GeoSource[];
  /** Needed for a geo model, and for the country when a control that is a mean has several geos. */
  population?: Population;
  /** Pairs of a geo and the geo it is put in (a prefecture and its broadcast area, say). */
  groups?: [geo: string, target: string][];
  /** Sums the files to the country: a national table, which the evaluation of an event takes. */
  country?: boolean;
}

/** One value a period that every geo reads (a national series), or a row per geo, the geos in the order of the table's. */
export type GeoSeries = ArrayLike<number> | ArrayLike<number>[];

/**
 * What a prepared geo table says of a channel: the flags from the inputs, and `national_only` for one
 * without a series per geo. That one is information: no reliability label reads it.
 */
export type GeoInputFlag = InputFlag | "national_only";

/** A channel of a prepared geo table: every series a row per geo, or all of them national. */
export interface PreparedGeoChannel extends Omit<PreparedChannel, "spend" | "media" | "mediaHistory" | "frequency" | "frequencyHistory" | "flags"> {
  spend: number[] | number[][];
  media: number[] | number[][];
  mediaHistory: number[] | number[][];
  frequency: number[] | number[][] | null;
  frequencyHistory: number[] | number[][] | null;
  flags: GeoInputFlag[];
}

/** A mediator of a prepared geo table: a row per geo, or national. */
export interface PreparedGeoMediator extends Omit<PreparedMediator, "values" | "history"> {
  values: number[] | number[][];
  history: number[] | number[][];
}

/** The table of a geo model; what it reports is of the country. */
export interface PreparedGeoTable extends Omit<PreparedTable, "kpi" | "channels" | "controls" | "mediators"> {
  /** The geos, in the order of the rows of every series. */
  geos: string[];
  population: number[];
  kpi: number[][];
  channels: PreparedGeoChannel[];
  /** `mean` as the project's control has it; a declared period is not. */
  controls: { name: string; values: number[] | number[][]; mean: boolean }[];
  mediators: PreparedGeoMediator[];
}

/** What `Engine.prepareGeo` makes. */
export interface GeoPreparation {
  /** The table of a geo model, or a national one for the country or a KPI of one geo (`isGeoTable` tells). */
  table: PreparedTable | PreparedGeoTable;
  /** The rows of the population table whose geo the project does not have: the first 20, and the number of all. */
  ignoredPopulation: string[];
  ignoredPopulationCount: number;
  /** Per source of a channel, the geos of the project (after `groups`) its file has no row of: they count as zero. Only sources that lack some. */
  absentGeos: { source: string; geos: string[] }[];
}

/** A channel of a geo model: every series a row per geo, or all of them national. */
export interface GeoModelChannel extends Omit<ModelChannel, "spend" | "media" | "frequency" | "mediaHistory" | "frequencyHistory" | "flags"> {
  spend: GeoSeries;
  media: GeoSeries;
  frequency: GeoSeries | null;
  mediaHistory?: GeoSeries;
  frequencyHistory?: GeoSeries | null;
  flags?: GeoInputFlag[];
}

/** A mediator of a geo model: a row per geo, or one series of the country, whose own model is then national. */
export interface GeoModelMediator extends Omit<ModelMediator, "series" | "history" | "movers"> {
  series: GeoSeries;
  history?: GeoSeries;
  movers?: GeoModelChannel[];
}

/** What a model of two or more geos is built from. Its results are the country's. */
export interface GeoModel extends Omit<Model, "kpi" | "controls" | "channels" | "mediators"> {
  /** A row per geo. */
  kpi: ArrayLike<number>[];
  /** The population of each geo, in the order of the rows. */
  population: number[];
  controls: GeoSeries[];
  /**
   * For each control whether it is read per capita, over the population of its geo (MODEL.md
   * "Geography"): only for a control with a row per geo. None is when left out.
   */
  controlsPerCapita?: boolean[];
  /**
   * For each control whether it is a mean, as a price or a temperature is: the country's series the
   * labels read (`kpi_like_control`) is then its average by population, not its sum. None when left out.
   */
  controlsMean?: boolean[];
  channels: GeoModelChannel[];
  mediators?: GeoModelMediator[];
}

/** A national model or a model of geos (`isGeoModel` tells). */
export type AnyModel = Model | GeoModel;

// The JSON report of a run (`toReport`). A change that breaks a reader raises `schemaVersion`.

/** What `toReport` takes: a run with its table and model, and what was asked of it. */
export interface ReportInput {
  /** The table the model was made of. */
  table: PreparedTable | PreparedGeoTable;
  model: AnyModel;
  run: Pick<Run, "results">;
  /** The options the run was sampled with, which the report records. */
  options: SampleOptions;
  /** The run by month or by any span (`Engine.spans`); none when left out. */
  spans?: SpanResults[];
  reallocation?: Reallocation | null;
  forecast?: Forecast | null;
  /** Whether to give the run period by period, most of the size of a report; true when left out. */
  periods?: boolean;
}

/** A `Summary` rounded to 6 significant digits; null for a number there is none of. */
export interface Estimate {
  mean: number | null;
  q05: number | null;
  q50: number | null;
  q95: number | null;
}

/** The numbers of a channel in a report beside its name and its label in the run. */
export type ReportChannel<T> = { name: string; label: Level } & T;

/** What a mediator brings without the advertising. */
export type ReportOwn = ReportChannel<{ own: Estimate | null }>;

/** A part of a channel's effect in a report. */
export interface ReportPart {
  label: Level;
  flags: Flag[];
  contribution: Estimate | null;
  share: Estimate | null;
  roi: Estimate | null;
}

/**
 * A run as one JSON object: dates are `YYYY-MM-DD`, every list has one item per channel, period or
 * span, and a number there is none of (an ROI without spend) is null, never left out.
 */
export interface Report {
  schemaVersion: 1;
  engineVersion: string;
  sampler: { seed: number; chains: number; warmup: number; draws: number; targetAccept: number };
  data: {
    period: Granularity;
    periods: number;
    /** The first day of the first period and the last day of the last. */
    start: string;
    end: string;
    kpi: number | null;
    /** The value of one unit of the KPI, 1 for a KPI in currency. */
    kpiValue: number;
    spend: number | null;
    /** Empty for a national model. */
    regions: string[];
    controls: string[];
  };
  run: {
    dataLevel: Level;
    pointsPerEffect: number | null;
    divergent: number;
    draws: number;
    flags: Flag[];
    /** The controls that are mostly the KPI again. */
    kpiLikeControls: string[];
  };
  /** Every channel together. */
  total: { roi: Estimate | null; label: Level; baselineShare: Estimate | null };
  channels: ReportChannel<{
    flags: Flag[];
    spend: number | null;
    contribution: Estimate | null;
    share: Estimate | null;
    roi: Estimate | null;
    marginalRoi: Estimate | null;
    responseCurve: { multiplier: number; spend: number | null; contribution: Estimate | null }[];
    /** With mediators, the direct part and that through each mediator the channel moves; else null. */
    parts: { direct: ReportPart; mediators: ({ name: string } & ReportPart)[] } | null;
  }>[];
  mediators: (ReportOwn & { flags: Flag[] })[];
  /** Empty when none were given. */
  spans: {
    name: string;
    start: string;
    periods: number;
    kpi: number | null;
    baseline: Estimate | null;
    mediators: ReportOwn[];
    channels: ReportChannel<{ spend: number | null; contribution: Estimate | null; roi: Estimate | null }>[];
  }[];
  /** Empty when left out. */
  periods: {
    start: string;
    kpi: number | null;
    baseline: Estimate | null;
    mediators: ReportOwn[];
    channels: ReportChannel<{ spend: number | null; contribution: Estimate | null }>[];
  }[];
  reallocation: {
    budget: number | null;
    uplift: Estimate | null;
    totalBefore: Estimate | null;
    totalAfter: Estimate | null;
    channels: ReportChannel<{
      spendBefore: number | null;
      spendAfter: number | null;
      contributionBefore: Estimate | null;
      contributionAfter: Estimate | null;
      roiAfter: Estimate | null;
    }>[];
  } | null;
  forecast: {
    expected: Estimate | null;
    predicted: Estimate | null;
    uplift: Estimate | null;
    channels: ReportChannel<{ contribution: Estimate | null }>[];
    periods: {
      start: string;
      expected: Estimate | null;
      predicted: Estimate | null;
      baseline: Estimate | null;
      mediators: ReportOwn[];
      channels: ReportChannel<{ contribution: Estimate | null }>[];
    }[];
  } | null;
  /** What each flag in the report says, in English. */
  explanations: { code: Flag; says: string }[];
}
