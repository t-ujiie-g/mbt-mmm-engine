// Models from prepared tables, cut to periods, and as the worker takes them: plain arrays.
import { isoMonth, weekdayOf } from "./days.ts";
import { isGeoTable, mapRows } from "./geo.ts";
import type { AnyModel, GeoModel, GeoModelChannel, GeoModelMediator, GeoNextMovePlan, GeoSeries, Level, Model, PartResults, Parts, Plan, PreparedGeoTable, PreparedTable, Priors, Results, Run, RunDraws, Span, SpanPart, SpanResults, Summary } from "./types.ts";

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

/** The mediators of a prepared table, the channels that move each by their places in the table's. */
function mediatorsOf(table: PreparedTable | PreparedGeoTable): GeoModelMediator[] {
  const names = table.channels.map((c) => c.name);
  return table.mediators.map((m) => ({ name: m.name, series: m.values, history: m.history, movedBy: m.movedBy.map((name) => names.indexOf(name)) }));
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
      mediaHistory: c.mediaHistory,
      frequencyHistory: c.frequencyHistory,
      flags: [...c.flags],
    })),
    ...(table.mediators.length > 0 ? { mediators: mediatorsOf(table) } : {}),
    periodsPerYear: table.periodsPerYear,
    kpiValue: options.kpiValue,
    ...(table.period === "day" && table.starts.length > 0 ? { firstWeekday: weekdayOf(table.starts[0]) } : {}),
    // A table stored by an earlier version has no `recorded`.
    ...(table.recorded?.includes(false) ? { recorded: table.recorded } : {}),
  };
  if (!isGeoTable(table)) return model as Model;
  return { ...model, population: table.population, controlsMean: table.controls.map((c) => c.mean) } as GeoModel;
}

/**
 * The periods of `model` from `from` up to `to` (excluded), or to its end without `to`, as plain
 * arrays; the media and the mediators before the KPI stay with the first period, and `recorded` is
 * left out when all of them have a record.
 */
export function sliceModel<M extends AnyModel>(model: M, from: number, to?: number): M {
  const slice = (series: GeoSeries) => mapRows(series, (row) => Array.from(row).slice(from, to));
  const history = (series: GeoSeries | null | undefined) => (from > 0 || !series ? undefined : mapRows(series, (row) => Array.from(row)));
  const settings = ({ priors, flags }: { priors?: Priors; flags?: GeoModelChannel["flags"] }) => ({ ...(priors && { priors: { ...priors } }), ...(flags && { flags: [...flags] }) });
  const channel = (c: GeoModelChannel) => ({
    ...c,
    ...settings(c),
    spend: slice(c.spend),
    media: slice(c.media),
    frequency: c.frequency === null ? null : slice(c.frequency),
    mediaHistory: history(c.mediaHistory),
    frequencyHistory: history(c.frequencyHistory),
  });
  const mediator = (m: GeoModelMediator) => ({ ...m, ...settings(m), series: slice(m.series), history: history(m.history), movedBy: [...m.movedBy], movers: m.movers?.map(channel) });
  const { recorded, ...rest } = model;
  const kept = recorded && Array.from(recorded).slice(from, to);
  const { config, population, controlsPerCapita, controlsMean } = model as Partial<GeoModel>;
  return {
    ...(rest as M),
    ...(config && { config: { ...config } }),
    ...(population && { population: [...population] }),
    ...(controlsPerCapita && { controlsPerCapita: [...controlsPerCapita] }),
    ...(controlsMean && { controlsMean: [...controlsMean] }),
    ...(kept?.includes(false) ? { recorded: kept } : {}),
    kpi: slice(model.kpi),
    controls: model.controls.map(slice),
    channels: model.channels.map(channel),
    ...(model.mediators === undefined ? {} : { mediators: model.mediators.map(mediator) }),
  };
}

/** `model` as plain objects and arrays, for a message, which cannot carry a UI framework's proxies. */
export const plain = <M extends AnyModel>(model: M): M => sliceModel(model, 0);

/** A plan of `model` as the worker takes it: plain arrays. Throws `RangeError` without a planned frequency. */
export function planMessage(model: AnyModel, plan: Omit<Plan, "noiseSeed"> | GeoNextMovePlan) {
  for (const [i, c] of model.channels.entries()) {
    if (c.variable === "reach_frequency" && !plan.frequency?.[i]) throw new RangeError(`mbt-mmm: the plan has no frequency for "${c.name}", a channel of reach and frequency`);
  }
  const series = (values: GeoSeries | null) => (values === null ? null : mapRows(values, (row) => Array.from(row)));
  return {
    horizon: plan.horizon,
    controls: plan.controls.map(series),
    media: plan.media.map(series),
    frequency: plan.frequency?.map(series) ?? null,
  };
}

/** The draws of a run's chains and of its mediators' (`mediators`), for a message; the run keeps its own. */
export function drawsOf(run: RunDraws) {
  const plainChains = (chains: RunDraws["chains"]) => chains.map((c) => ({ draws: c.draws, divergent: c.divergent }));
  return { chains: plainChains(run.chains), mediators: (run.mediators ?? []).map((m) => plainChains(m.chains)) };
}

/** Whether `a` and `b`, channels or mediators, have the same names in the same order. */
export const sameNames = (a: { name: string }[], b: { name: string }[]): boolean => a.length === b.length && a.every((x, i) => x.name === b[i].name);

/** The results of `run`, checked to be of the channels and mediators of `model`. */
export function resultsOf(model: AnyModel, { results }: Pick<Run, "results">): Results {
  if (!sameNames(model.channels as { name: string }[], results.channels) || !sameNames(model.mediators ?? [], results.mediators)) {
    throw new RangeError("mbt-mmm: the run is of other channels or mediators than the model");
  }
  return results;
}

/** Each channel's label in `run`, a run of `model`. */
export const labelsOf = (model: AnyModel, run: Pick<Run, "results">): Level[] => resultsOf(model, run).channels.map((c) => c.reliability.label);

type Unlabelled = Omit<SpanPart, "label">;

/** What the worker finds of a span: `SpanResults` without the labels of the run. */
export interface SpanFound {
  kpi: number;
  spend: number[];
  baseline: Summary;
  own: Summary[];
  channels: (Unlabelled & { parts: Parts<Unlabelled> | null })[];
}

/** What was found of `span`, with the labels `results` give each channel, part and mediator. */
export function labelledSpan(span: Span, { kpi, spend, baseline, own, channels }: SpanFound, results: Results): SpanResults {
  return {
    span,
    kpi,
    spend,
    baseline,
    mediators: own.map((summary, j) => ({ own: summary, label: results.mediators[j].reliability.label })),
    channels: channels.map((c, i) => {
      const { reliability, parts } = results.channels[i];
      return { ...c, label: reliability.label, parts: c.parts && parts && labelledParts(c.parts, parts) };
    }),
  };
}

function labelledParts(found: Parts<Unlabelled>, results: Parts<PartResults>): Parts<SpanPart> {
  return {
    direct: { ...found.direct, label: results.direct.label },
    mediators: results.mediators.map((part, j) => part && { ...found.mediators[j]!, label: part.label }),
  };
}
