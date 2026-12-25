// A run as one JSON object that is read without its table and model (docs/results.md "A JSON report").
import { isoDay, startAfter } from "./days.ts";
import { FLAG_EXPLANATIONS } from "./explanations.ts";
import { isGeoTable, nationalSeries, periodsOf } from "./geo.ts";
import { samplerSettings } from "./settings.ts";
import type { AnyModel, Estimate, Flag, Forecast, PartResults, PreparedGeoTable, PreparedTable, Reallocation, Report, ReportInput, Results, SpanResults, Summary } from "./types.ts";
import { ENGINE_VERSION } from "./version.ts";

/** The significant digits of an estimate, far finer than its interval, and of a total of the data. */
const ESTIMATE_DIGITS = 6;
const TOTAL_DIGITS = 12;

const rounded = (value: number, digits: number): number | null => (Number.isFinite(value) ? Number(value.toPrecision(digits)) : null);

function estimate({ mean, q05, q50, q95 }: Summary): Estimate | null {
  if (Number.isNaN(q50)) return null;
  const of = (value: number) => rounded(value, ESTIMATE_DIGITS);
  return { mean: of(mean), q05: of(q05), q50: of(q50), q95: of(q95) };
}

const total = (values: ArrayLike<number>) => rounded(Array.from(values).reduce((a, b) => a + b, 0), TOTAL_DIGITS);

/** What a channel or a mediator is called and how far to trust it: beside its numbers wherever they stand. */
interface Labelled {
  name: string;
  label: Report["channels"][number]["label"];
}

/**
 * The report of a run: plain values for `JSON.stringify`, dated and with the names, labels and
 * reasons beside the numbers. Throws `RangeError` when the table is not the model's or a result
 * not the run's.
 */
export function toReport({ table, model, run, options, spans = [], reallocation = null, forecast = null, periods = true }: ReportInput): Report {
  const { results } = run;
  checkTogether(table, model, results, { spans, reallocation, forecast });
  const channels: Labelled[] = results.channels.map(({ name, reliability }) => ({ name, label: reliability.label }));
  const mediators: Labelled[] = results.mediators.map(({ name, reliability }) => ({ name, label: reliability.label }));
  const spend = model.channels.map((c) => nationalSeries(c.spend));
  const kpi = nationalSeries(model.kpi);
  const controls = table.controls.map((c) => c.name);
  const { multipliers: _, ...sampler } = samplerSettings(options);
  const { run: whole, layers } = results;
  return {
    schemaVersion: 1,
    engineVersion: ENGINE_VERSION,
    sampler,
    data: {
      period: table.period,
      periods: kpi.length,
      start: isoDay(table.starts[0]),
      end: isoDay(startAfter(table.starts.at(-1)!, table.period) - 1),
      kpi: total(kpi),
      kpiValue: model.kpiValue ?? 1,
      spend: total(spend.map((s) => total(s) ?? NaN)),
      regions: isGeoTable(table) ? [...table.geos] : [],
      controls,
    },
    run: {
      dataLevel: whole.dataLevel,
      pointsPerEffect: rounded(whole.pointsPerEffect, ESTIMATE_DIGITS),
      divergent: whole.divergent,
      draws: whole.draws,
      flags: [...whole.flags],
      kpiLikeControls: whole.kpiLikeControls.map((k) => controls[k]),
    },
    total: { roi: estimate(layers.all.roi), label: layers.all.label, baselineShare: estimate(results.baselineShare) },
    channels: results.channels.map((c, i) => ({
      ...channels[i],
      flags: [...c.reliability.flags],
      spend: total(spend[i]),
      contribution: estimate(c.contribution),
      share: estimate(c.share),
      roi: estimate(c.roi),
      marginalRoi: estimate(c.marginalRoi),
      responseCurve: results.multipliers.map((multiplier, k) => ({
        multiplier,
        spend: total(Array.from(spend[i], (x) => multiplier * x)),
        contribution: estimate(c.responseCurve[k]),
      })),
      parts: c.parts && {
        direct: partOf(c.parts.direct),
        mediators: c.parts.mediators.flatMap((part, j) => (part === null ? [] : [{ name: mediators[j].name, ...partOf(part) }])),
      },
    })),
    mediators: results.mediators.map((m, j) => ({ ...mediators[j], flags: [...m.reliability.flags], own: estimate(m.ownTotal) })),
    spans: spans.map(({ span, ...found }) => ({
      name: span.name,
      start: isoDay(table.starts[span.first]),
      periods: span.periods,
      kpi: rounded(found.kpi, TOTAL_DIGITS),
      baseline: estimate(found.baseline),
      mediators: found.mediators.map((m, j) => ({ ...mediators[j], own: estimate(m.own) })),
      channels: found.channels.map((c, i) => ({ ...channels[i], spend: rounded(found.spend[i], TOTAL_DIGITS), contribution: estimate(c.contribution), roi: estimate(c.roi) })),
    })),
    periods: !periods
      ? []
      : table.starts.map((start, t) => ({
          start: isoDay(start),
          kpi: rounded(kpi[t], TOTAL_DIGITS),
          baseline: estimate(results.baseline[t]),
          mediators: results.mediators.map((m, j) => ({ ...mediators[j], own: estimate(m.own[t]) })),
          channels: channels.map((c, i) => ({ ...c, spend: rounded(spend[i][t], TOTAL_DIGITS), contribution: estimate(results.contributions[i][t]) })),
        })),
    reallocation: reallocation && reallocationOf(reallocation, channels),
    forecast: forecast && forecastOf(forecast, table, channels, mediators),
    explanations: explained(results),
  };
}

function partOf({ label, flags, contribution, share, roi }: PartResults) {
  return { label, flags: [...flags], contribution: estimate(contribution), share: estimate(share), roi: estimate(roi) };
}

function reallocationOf({ budget, uplift, totalBefore, totalAfter, channels }: Reallocation, labelled: Labelled[]): Report["reallocation"] {
  return {
    budget: rounded(budget, TOTAL_DIGITS),
    uplift: estimate(uplift),
    totalBefore: estimate(totalBefore),
    totalAfter: estimate(totalAfter),
    channels: channels.map((c, i) => ({
      ...labelled[i],
      spendBefore: rounded(c.spendBefore, TOTAL_DIGITS),
      spendAfter: rounded(c.spendAfter, TOTAL_DIGITS),
      contributionBefore: estimate(c.contributionBefore),
      contributionAfter: estimate(c.contributionAfter),
      roiAfter: estimate(c.roiAfter),
    })),
  };
}

function forecastOf(forecast: Forecast, { starts, period }: Pick<PreparedTable, "starts" | "period">, channels: Labelled[], mediators: Labelled[]): Report["forecast"] {
  let start = starts.at(-1)!;
  return {
    expected: estimate(forecast.expectedTotal),
    predicted: forecast.predictedTotal && estimate(forecast.predictedTotal),
    uplift: estimate(forecast.uplift),
    channels: channels.map((c, i) => ({ ...c, contribution: estimate(forecast.channelTotals[i]) })),
    periods: forecast.expected.map((expected, h) => {
      start = startAfter(start, period);
      return {
        start: isoDay(start),
        expected: estimate(expected),
        predicted: forecast.predicted && estimate(forecast.predicted[h]),
        baseline: estimate(forecast.baseline[h]),
        mediators: mediators.map((m, j) => ({ ...m, own: estimate(forecast.own[j][h]) })),
        channels: channels.map((c, i) => ({ ...c, contribution: estimate(forecast.contributions[i][h]) })),
      };
    }),
  };
}

/** Every flag the report holds, once, with what it says. */
function explained({ run, channels, mediators }: Results): Report["explanations"] {
  const parts = channels.flatMap((c) => (c.parts === null ? [] : [c.parts.direct, ...c.parts.mediators]));
  const held: Flag[][] = [run.flags, ...[...channels, ...mediators].map((c) => c.reliability.flags), ...parts.map((part) => part?.flags ?? [])];
  return [...new Set(held.flat())].map((code) => ({ code, says: FLAG_EXPLANATIONS[code] }));
}

function checkTogether(table: PreparedTable | PreparedGeoTable, model: AnyModel, results: Results, others: { spans: SpanResults[]; reallocation: Reallocation | null; forecast: Forecast | null }) {
  const refuse = (what: string) => {
    throw new RangeError(`mbt-mmm: a report of ${what}`);
  };
  const [T, C] = [table.starts.length, results.channels.length];
  if (periodsOf(model) !== T || results.baseline.length !== T) refuse("a table, a model and a run of different periods");
  if (table.controls.length !== model.controls.length) refuse("a table and a model of different controls");
  if (model.channels.length !== C || !model.channels.every((c, i) => c.name === results.channels[i].name)) refuse("a model and a run of different channels");
  if (!others.spans.every((s) => s.channels.length === C)) refuse("a run and spans of different channels");
  if (others.reallocation !== null && others.reallocation.channels.length !== C) refuse("a run and a reallocation of different channels");
  if (others.forecast !== null && others.forecast.channelTotals.length !== C) refuse("a run and a forecast of different channels");
}
