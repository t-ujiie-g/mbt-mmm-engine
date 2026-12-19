// The limits the engine holds inputs and runs to (FORMATS.md "Engine exports", `mmm_limits`),
// copied so that a page can word its messages without starting the engine. The copy is checked
// against the engine's own constants by engine_worker/js/entry.test.mjs.

/** The engine's limits, in the order `mmm_limits` writes them. */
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
  /** The calendar share of a channel's variable and of the KPI from which both together give `seasonal_overlap`. */
  seasonOverlap: 0.4,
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
} as const;

// The package's own limits on the templates file (FORMATS.md "On-device storage"); not the engine's.

/** The most templates kept; a save beyond it drops the least recently updated. */
export const MAX_TEMPLATES = 200;
/** The longest template key, in UTF-16 code units (JavaScript string length). */
export const MAX_TEMPLATE_KEY = 4096;
/** The largest template value, in bytes of its UTF-8 JSON. */
export const MAX_TEMPLATE_VALUE_BYTES = 64 * 1024;
/** The largest templates file; a larger one reads as no templates, and a save drops the oldest to stay under it. */
export const MAX_TEMPLATES_FILE_BYTES = 4 * 1024 * 1024;
