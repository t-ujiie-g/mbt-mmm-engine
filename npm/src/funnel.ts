// The models of a full funnel (MODEL.md "Two stages"): the outcome model, which reads each mediator
// as one more channel, and the model of each mediator. Made in the worker from the page's one model.
import * as glue from "../../engine_worker/js/engine.mjs";
import { averageSeries, isGeoModel, isPerGeo, mapRows, nationalFrequency, nationalSeries } from "./geo.ts";
import { NATIONAL_ONLY } from "./names.ts";
import type { AnyModel, GeoModelChannel, GeoModelMediator, GeoSeries } from "./types.ts";

/** The models of a run: the outcome model, and each mediator's with the channel of the outcome model each of its own is. */
export interface FunnelModels {
  outcome: glue.ModelValues;
  mediators: { model: glue.ModelValues; movedBy: number[] }[];
}

/** The models of `model`: itself alone without mediators. */
export function funnelModels(e: WebAssembly.Exports, model: AnyModel): FunnelModels {
  const mediators: GeoModelMediator[] = model.mediators ?? [];
  mediators.forEach((m) => check(m, model.channels.length));
  if (mediators.length === 0) return { outcome: model, mediators: [] };
  return {
    outcome: { ...model, channels: [...model.channels, ...mediators.map(asChannel)] },
    mediators: mediators.map((m) => ({ model: mediatorModel(e, model, m), movedBy: m.movedBy })),
  };
}

function check({ name, movedBy, movers }: GeoModelMediator, channels: number): void {
  if (!movedBy.every((c, k) => Number.isInteger(c) && c >= 0 && c < channels && movedBy.indexOf(c) === k)) {
    throw new RangeError(`the channels that move ${name} are channels of the model, each once`);
  }
  if (movers !== undefined && movers.length !== movedBy.length) throw new RangeError(`${name} has one mover per channel that moves it`);
}

// The channel of the outcome model a mediator is: linear, with a share and no spend.
function asChannel(m: GeoModelMediator): glue.ChannelValues {
  const spend = mapRows(m.series, (row) => new Array<number>(row.length).fill(0));
  return { variable: "linear", effect: "share", spend, media: m.series, frequency: null, mediaHistory: m.history, priors: m.priors };
}

const sum = (series: GeoSeries) => nationalSeries(series).reduce((a, b) => a + b, 0);

// The model of a mediator: a count without a value per unit. A mediator of the country beside a KPI
// per geo has a national model (MODEL.md "What goes through a mediator").
function mediatorModel(e: WebAssembly.Exports, model: AnyModel, m: GeoModelMediator): glue.ModelValues {
  const movers: GeoModelChannel[] = m.movers ?? m.movedBy.map((c) => model.channels[c]);
  const spend = movers.map((c) => sum(c.spend));
  // Without a prior the mediator or the spend has no positive total, which the build refuses.
  const paid = glue.paidTotalPrior(e, sum(m.series), spend.filter((s) => s > 0)) as object | null;
  const channels = movers.map((c, k) => ({
    ...c,
    effect: spend[k] > 0 ? "roi" : "share",
    priors: { ...glue.defaultPriors(e, c.variable), ...(spend[k] > 0 ? paid : {}) },
    // `reported_kpi` is about the KPI of the outcome model.
    flags: c.flags?.filter((flag) => flag !== "reported_kpi"),
  }));
  const { periodsPerYear, config, firstWeekday, controls } = model;
  const its = { kpi: m.series, periodsPerYear, config, firstWeekday };
  if (!isGeoModel(model)) return { ...its, controls, channels };
  const { population, controlsPerCapita, controlsMean } = model;
  if (isPerGeo(m.series)) return { ...its, population, controls, controlsPerCapita, controlsMean, channels };
  const country = model.controls.map((series, k) => (controlsMean?.[k] ? averageSeries(series, population) : nationalSeries(series)));
  return { ...its, controls: country, channels: channels.map(ofCountry) };
}

// A channel with the series of the country.
function ofCountry(c: glue.ChannelValues): glue.ChannelValues {
  const seen = (reach: GeoSeries | undefined, frequency: GeoSeries | null | undefined) => (reach && frequency ? nationalFrequency(reach, frequency) : null);
  return {
    ...c,
    spend: nationalSeries(c.spend),
    media: nationalSeries(c.media),
    frequency: seen(c.media, c.frequency),
    mediaHistory: c.mediaHistory && nationalSeries(c.mediaHistory),
    frequencyHistory: seen(c.mediaHistory, c.frequencyHistory),
    flags: c.flags?.filter((flag) => flag !== NATIONAL_ONLY),
  };
}
