// The JSON report of a run (`toReport`). A change that breaks a reader raises `schemaVersion`.
import type { Layered } from "./layers.ts";
import type { AnyModel, Flag, Forecast, Granularity, Level, PreparedGeoTable, PreparedTable, Reallocation, Run, SampleOptions, SpanResults } from "./types.ts";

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
  /** What `layered` read from this run and that of its groups: the labels it lowered, and the groups; none when left out. */
  layers?: Layered | null;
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

/** The numbers of a channel in a report beside its name and its label, across the layers when they were given. */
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
    /** The first and last day of each gap in the record of the KPI, whose total leaves them out; empty without any. */
    gaps: { start: string; end: string }[];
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
  /** Every channel together, from the run of the groups when the layers were given. */
  total: { roi: Estimate | null; label: Level; baselineShare: Estimate | null };
  channels: ReportChannel<{
    flags: Flag[];
    /** Its group of the layers and the channel it trades off with there; null without. */
    group: string | null;
    tradesOffWith: string | null;
    spend: number | null;
    contribution: Estimate | null;
    share: Estimate | null;
    roi: Estimate | null;
    marginalRoi: Estimate | null;
    responseCurve: { multiplier: number; spend: number | null; contribution: Estimate | null }[];
    /** With mediators, the direct part and that through each mediator the channel moves; else null. */
    parts: { direct: ReportPart; mediators: ({ name: string } & ReportPart)[] } | null;
  }>[];
  /** The groups of the layers, from a run of their own: their numbers do not add up with those of the channels. */
  groups: {
    name: string;
    label: Level;
    flags: Flag[];
    channels: string[];
    spend: number | null;
    roi: Estimate | null;
    /** The ROI of its channels together in the run of the channels. */
    channelsRoi: Estimate | null;
  }[];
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
    /** Whether the period has a record of the KPI; without one `kpi` is null. */
    recorded: boolean;
    kpi: number | null;
    baseline: Estimate | null;
    mediators: ReportOwn[];
    channels: ReportChannel<{ spend: number | null; contribution: Estimate | null }>[];
  }[];
  reallocation: {
    budget: number | null;
    /** The first day of each period whose spend was split; null for the whole data. */
    periods: string[] | null;
    uplift: Estimate | null;
    totalBefore: Estimate | null;
    totalAfter: Estimate | null;
    channels: ReportChannel<{
      spendBefore: number | null;
      spendAfter: number | null;
      /** The new spend over the present one past which the data has not seen it. */
      boundary: number | null;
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
