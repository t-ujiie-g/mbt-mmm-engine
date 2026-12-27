// A run as one JSON object that is read without its table and model (docs/results.md "A JSON report").
import { isoDay, startAfter } from "./days.ts";
import { FLAG_EXPLANATIONS } from "./explanations.ts";
import { isGeoTable, nationalSeries, periodsOf, recordedOf } from "./geo.ts";
import { samplerSettings } from "./settings.ts";
import type { Layered } from "./layers.ts";
import type { Estimate, Report, ReportInput } from "./report-types.ts";
import type { Flag, Forecast, PartResults, PreparedTable, Reallocation, Results, Summary } from "./types.ts";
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
export function toReport({ table, model, run, options, spans = [], reallocation = null, forecast = null, layers = null, periods = true }: ReportInput): Report {
  const { results } = run;
  checkTogether({ table, model, spans, reallocation, forecast, layers }, results);
  const channels: Labelled[] = results.channels.map(({ name, reliability }, i) => ({ name, label: layers?.media[i].label ?? reliability.label }));
  const mediators: Labelled[] = results.mediators.map(({ name, reliability }) => ({ name, label: reliability.label }));
  const spend = model.channels.map((c) => nationalSeries(c.spend));
  const kpi = nationalSeries(model.kpi);
  const recorded = recordedOf(model);
  const controls = table.controls.map((c) => c.name);
  const { multipliers: _, ...sampler } = samplerSettings(options);
  const { run: whole } = results;
  const all = layers?.all ?? results.layers.all;
  return {
    schemaVersion: 1,
    engineVersion: ENGINE_VERSION,
    sampler,
    data: {
      period: table.period,
      periods: kpi.length,
      start: isoDay(table.starts[0]),
      end: isoDay(startAfter(table.starts.at(-1)!, table.period) - 1),
      gaps: gapsOf(table),
      kpi: total(kpi.filter((_, t) => recorded[t])),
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
    total: { roi: estimate(all.roi), label: all.label, baselineShare: estimate(results.baselineShare) },
    channels: results.channels.map((c, i) => ({
      ...channels[i],
      flags: [...(layers?.media[i].flags ?? c.reliability.flags)],
      group: layers?.groups[layers.media[i].group]?.name ?? null,
      tradesOffWith: channels[layers?.media[i].partner ?? -1]?.name ?? null,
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
    groups: layers === null ? [] : groupsOf(layers, spend),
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
          recorded: recorded[t],
          kpi: recorded[t] ? rounded(kpi[t], TOTAL_DIGITS) : null,
          baseline: estimate(results.baseline[t]),
          mediators: results.mediators.map((m, j) => ({ ...mediators[j], own: estimate(m.own[t]) })),
          channels: channels.map((c, i) => ({ ...c, spend: rounded(spend[i][t], TOTAL_DIGITS), contribution: estimate(results.contributions[i][t]) })),
        })),
    reallocation: reallocation && reallocationOf(reallocation, table.starts, channels),
    forecast: forecast && forecastOf(forecast, table, channels, mediators),
    explanations: explained(results, layers),
  };
}

// A table stored by an earlier version has no `gaps`.
const gapsOf = ({ gaps = [] }: Pick<PreparedTable, "gaps">) => gaps.map(({ first, last }) => ({ start: isoDay(first), end: isoDay(last) }));

function groupsOf({ groups, media }: Layered, spend: number[][]): Report["groups"] {
  return groups.map(({ name, label, flags, roi, mediaRoi }, g) => {
    const members = media.flatMap((m, i) => (m.group === g ? [i] : []));
    return {
      name,
      label,
      flags: [...flags],
      channels: members.map((i) => media[i].name),
      spend: total(members.flatMap((i) => spend[i])),
      roi: estimate(roi),
      channelsRoi: estimate(mediaRoi),
    };
  });
}

function partOf({ label, flags, contribution, share, roi }: PartResults) {
  return { label, flags: [...flags], contribution: estimate(contribution), share: estimate(share), roi: estimate(roi) };
}

function reallocationOf({ budget, periods, uplift, totalBefore, totalAfter, channels }: Reallocation, starts: number[], labelled: Labelled[]): Report["reallocation"] {
  return {
    budget: rounded(budget, TOTAL_DIGITS),
    periods: periods?.map((t) => isoDay(starts[t])) ?? null,
    uplift: estimate(uplift),
    totalBefore: estimate(totalBefore),
    totalAfter: estimate(totalAfter),
    channels: channels.map((c, i) => ({
      ...labelled[i],
      spendBefore: rounded(c.spendBefore, TOTAL_DIGITS),
      spendAfter: rounded(c.spendAfter, TOTAL_DIGITS),
      boundary: rounded(c.boundary, ESTIMATE_DIGITS),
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
function explained({ run, channels, mediators }: Results, layers: Layered | null): Report["explanations"] {
  const parts = channels.flatMap((c) => (c.parts === null ? [] : [c.parts.direct, ...c.parts.mediators]));
  const held: Flag[][] = [run.flags, ...[...channels, ...mediators].map((c) => c.reliability.flags), ...parts.map((part) => part?.flags ?? []), ...[...(layers?.media ?? []), ...(layers?.groups ?? [])].map((l) => l.flags)];
  return [...new Set(held.flat())].map((code) => ({ code, says: FLAG_EXPLANATIONS[code] }));
}

/** The names of `a` are those of `b`, in the same order. */
const sameNames = (a: { name: string }[], b: { name: string }[]) => a.length === b.length && a.every((x, i) => x.name === b[i].name);

/** What comes with a run is of that run, as far as names, counts and periods tell. */
function checkTogether({ table, model, spans, reallocation, forecast, layers }: Required<Omit<ReportInput, "run" | "options" | "periods">>, { baseline, channels, mediators }: Results) {
  const [T, C, J] = [table.starts.length, channels.length, mediators.length];
  const refusals: [boolean, string][] = [
    [periodsOf(model) !== T || baseline.length !== T, "a table, a model and a run of different periods"],
    [table.controls.length !== model.controls.length, "a table and a model of different controls"],
    [!sameNames(model.channels as { name: string }[], channels), "a model and a run of different channels"],
    [!sameNames(model.mediators ?? [], mediators), "a model and a run of different mediators"],
    [spans.some((s) => s.channels.length !== C || s.mediators.length !== J || s.span.first + s.span.periods > T), "a run and spans of different channels, mediators or periods"],
    [reallocation !== null && !sameNames(reallocation.channels, channels), "a run and a reallocation of different channels"],
    [reallocation?.periods?.some((t) => t >= T) ?? false, "a run and a reallocation of different periods"],
    [forecast !== null && (forecast.channelTotals.length !== C || forecast.own.length !== J), "a run and a forecast of different channels or mediators"],
    [layers !== null && !sameNames(layers.media, channels), "a run and layers of different channels"],
  ];
  for (const [refused, what] of refusals) if (refused) throw new RangeError(`mbt-mmm: a report of ${what}`);
}
