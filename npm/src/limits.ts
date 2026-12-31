// The limits the engine holds inputs and runs to (FORMATS.md "Engine exports", `mmm_limits`),
// copied so that a page can word its messages without starting the engine. The copy is checked
// against the engine's own constants by engine_worker/js/inputs.test.mjs.

/** The engine's limits, in the order `mmm_limits` writes them. A release may change a value: read it from here. */
export const LIMITS = {
  /** The largest CSV file, in bytes. */
  fileBytes: 50 * 1024 * 1024,
  rows: 1_000_000,
  columns: 500,
  fieldLength: 10_000,
  cells: 10_000_000,
  /** The years a date may fall in. */
  firstYear: 1900,
  lastYear: 2200,
  /** The fewest periods of a prepared table. */
  minPeriods: 8,
  /** The most channels a file is split into by a column of channel names. */
  maxSplitChannels: 50,
  /** Reliability labels (MODEL.md "Reliability labels"): a channel active in fewer periods has `few_active_periods`. */
  minActivePeriods: 8,
  /** The ratio of the 95% to the 5% quantile of an effect above which it has `moderate_interval`. */
  intervalMedium: 3,
  /** The same ratio above which it has `wide_interval`. */
  intervalLow: 6,
  /** The share of divergent transitions from which every channel is low. */
  maxDivergentShare: 0.01,
  /** Below this many data points per effect the data level is low. */
  minPointsPerEffect: 5,
  /** The most distinct values a column of channel or campaign names may have to be listed for grouping. */
  maxSplitValues: 1000,
  /** The calendar share of the KPI from which a channel of `channelSeasonShare` has `seasonal_overlap`. */
  kpiSeasonShare: 0.4,
  /** The median contribution share below which a channel has `small_effect`. */
  minEffectShare: 0.02,
  /** The evaluation of an event (MODEL.md "Evaluation of an event"): the days before it whose mean is a channel's pace. */
  eventPaceDays: 56,
  /** The most check windows of an event. */
  eventChecks: 4,
  /** How far from 1 a check window's 90% interval may lie before it is off (MODEL.md "Reliability labels"). */
  eventCheckBand: 0.1,
  /** The check windows off from which an evaluated event is low. */
  eventChecksLow: 2,
  /** The periods of a year in a model of days. */
  daysPerYear: 365.25,
  /** The widest 90% interval of a check window, its 95% point over its 5% point, that can tell whether a baseline is off. */
  eventCheckWidth: 1.25,
  /** The correlation with the KPI from which a control is mostly the KPI again (`kpi_like_control`). */
  kpiLikeCorrelation: 0.95,
  /** The change of an event's multiplier, with a control at its usual level, from which the control moved with the event. */
  eventUsualChange: 0.05,
  /** The most geos of a geo model, after the mapping (FORMATS.md "Geography"). */
  maxGeos: 50,
  /** The calendar share of a channel's variable that gives `seasonal_overlap` under a KPI of `kpiSeasonShare`. */
  channelSeasonShare: 0.6,
  /** The season correlation of a channel with the KPI that gives `seasonal_overlap` by itself. */
  seasonCorrelation: 0.4,
  /** The days in a row without a KPI from which its periods have no record; fewer are `missing_kpi` (FORMATS.md "Data preparation", 7). */
  minGapDays: 14,
  /** The most KPIs of a plan per geo, its geos times its periods (MODEL.md "Next move of a geo model"). */
  maxGeoPlan: 4000,
} as const;

