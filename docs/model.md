# Models and priors

`modelOf` makes a model of a prepared table with every default. It is a plain object: change it with a copy, and keep the copies to compare them.

- [Checking the data before a run](#checking-the-data-before-a-run)
- [The KPI is a count](#the-kpi-is-a-count)
- [Priors](#priors)
- [Trend, season and carryover](#trend-season-and-carryover)
- [A run](#a-run)
- [Comparing models](#comparing-models)
- [Groups of channels](#groups-of-channels)

## Checking the data before a run

A run takes from half a minute to several minutes. These take milliseconds, and find what would make every label `low`:

```ts
import {
  type AnyModel, Engine, groupModel, type Grouping, type Layered, layered, mediaModel, type Model, modelOf, type PreparedTable, type Run, type SampleOptions,
} from "mbt-mmm";

export async function warnings(engine: Engine, table: PreparedTable): Promise<string[]> {
  const found: string[] = [];
  if (table.kpi.length < 2 * Math.floor(table.periodsPerYear)) found.push("under two years of data: every label will be low");
  const correlations = await engine.controlCorrelations(table.kpi, table.controls.map((c) => c.values));
  correlations.forEach(({ kpiLike }, i) => {
    if (kpiLike) found.push(`the control "${table.controls[i].name}" is mostly the KPI again: leave it out`);
  });
  const seasons = await engine.seasonOverlaps(table.kpi, table.channels.map((c) => c.media), table.periodsPerYear);
  seasons.forEach(({ overlaps }, i) => {
    if (overlaps) found.push(`"${table.channels[i].name}" runs in the season of the KPI`);
  });
  for (const { first, length } of await engine.recurringPeaks(table.kpi, table.periodsPerYear)) {
    found.push(`the KPI peaks every year for ${length} periods from period ${first} of the year: a sale to declare?`);
  }
  return found;
}
```

`recurringPeaks` counts the periods of the year from the first period of the table. With [gaps in the sales](data.md#gaps-in-the-sales) these checks read the periods with a record: a `kpi` that is NaN there says so by itself, and `calendarShares` of a channel takes `table.recorded` as its last argument.

## The KPI is a count

Orders or sign-ups have no currency. If a unit has a value, give it: `modelOf(table, { kpiValue: 80 })`, and the ROI is money per money.

Without a value, the ROI is units per currency and `1 / roi` is the cost per unit. The default prior of the ROI does not fit that scale, so give the channels with spend the prior made for this case:

```ts
export async function countModel(engine: Engine, table: PreparedTable): Promise<Model> {
  const model = modelOf(table);
  const total = (series: ArrayLike<number>) => Array.from(series).reduce((a, b) => a + b, 0);
  const known = Array.from(table.kpi).filter((_, t) => table.recorded[t]);
  const kpiTotal = (total(known) / known.length) * table.kpi.length; // a period without a record counts as the average
  const paid = model.channels.filter((c) => c.effect === "roi");
  const prior = await engine.paidTotalPrior(kpiTotal, paid.map((c) => total(c.spend)));
  if (prior === null) return model;
  const channels = model.channels.map(async (c) => (c.effect === "roi" ? { ...c, priors: { ...(await engine.defaultPriors(c.variable)), ...prior } } : c));
  return { ...model, channels: await Promise.all(channels) };
}
```

## Priors

A prior says what is plausible before the data is seen. The defaults are wide: an ROI between 0.28 and 5.4 with a probability of 90%. The less the data can tell, the more a prior decides, and the label then says `prior_dominated`.

Ask for what a person can answer, and let the engine turn it into the parameters:

| Question | Function |
| --- | --- |
| "Between what and what is the ROI, most likely?" | `roiPriorFromRange(low, high)` |
| "What did your experiment find, and how sure is it?" | `roiPriorFromEstimate(estimate, standardError)` |
| "How long does the effect last?" | `priorSteps()`, `carryover`: `unknown`, `quick`, `lasting` |
| "Where does more spend stop helping?" | `priorSteps()`, `saturation`: `default`, `early`, `late` |

```ts
export async function withSearchPrior(engine: Engine, model: Model): Promise<Model> {
  const roi = await engine.roiPriorFromRange(0.5, 3);
  if (roi === null) throw new Error("a range goes from a number above 0 to a larger one");
  const { carryover } = await engine.priorSteps();
  const priors = { ...(await engine.defaultPriors("media")), ...roi, ...carryover.quick };
  return { ...model, channels: model.channels.map((c) => (c.name === "search" ? { ...c, priors } : c)) };
}
```

- `priors` needs every field, so start from `defaultPriors`.
- `roiPriorReading(prior, value)` gives the range back, and the probability of an ROI above `value`, for a sentence beside the entry.
- **The saturation moves the ROI of a channel that spends about the same every week**, and the data usually cannot correct it. Try more than one step and compare. The carryover matters much less.
- The steps are for channels of the variable `media`; one of reach and frequency keeps its defaults.
- Widen the range of an experiment that is old, was small, or ran for less time than the effect lasts.
- A channel without spend has a prior on its share of the KPI, Beta(`shareA`, `shareB`), by default about 1%. Widen it (`shareB: 9`, about 10%) when the channel may be large.
- With mediators, the prior of an ROI is about the direct part of the effect.

## Trend, season and carryover

`model.config` sets the baseline. Without one the engine takes the defaults below, which suit most data. A config needs its first four fields.

| Field | Default |
| --- | --- |
| `nKnots` | the points at which the trend may bend: one per whole year, plus one |
| `fourierOrder` | how sharp the season may be: 8 for weeks, 6 for months, 0 under one year |
| `period` | the periods of a year: `model.periodsPerYear` |
| `maxLag` | how many periods an effect lasts at most: 8 |
| `seasonSd`, `seasonPower` | 1 and 1: how strongly the season is held back |
| `groupRho` | 0.5: how alike the ROIs of the channels of a group are ([groups](#groups-of-channels)) |
| `firstWeekday` | the weekday of the first day of a daily model, which `modelOf` sets |

## A run

```ts
export async function sampled(engine: Engine, model: AnyModel, options: SampleOptions, onProgress: (share: number) => void): Promise<Run> {
  const sampling = engine.sample(model, options);
  for await (const { done, total } of sampling) onProgress(Math.min(...done) / total);
  return sampling.result;
}
```

- **Stop it** with `sampling.cancel()` or an `AbortSignal` in `options.signal`; `result` then rejects with a `CancelledError`.
- **How long**: with the defaults, about 40 seconds for 3 years of weeks and 10 channels, and about 3 minutes for 10 regions and 4 channels (Chromium on an Apple M2). Each mediator adds about one more run. For a first look, `engine.quickResults(model)` answers in milliseconds, without intervals or labels. It gives no warning either: a narrow prior or an unusual `config` can move its numbers far, which only the labels of a run tell.
- **The same result again** takes the same data, settings, `seed` and version (`ENGINE_VERSION`). Record them with the results.
- Fewer `warmup` or `draws` are for trying a screen. Results to act on need the defaults: a run that has not converged says so (`not_converged`).
- **Keep a run** by storing it whole: it is plain objects and `Float64Array`s, which IndexedDB takes as they are. With its model, everything in [Planning](planning.md) works on it without sampling again. The package itself stores nothing.

## Comparing models

`fit` says how well a run follows the KPI. A model with more in it always follows better, so compare how well each predicts periods it has not seen. `holdout` leaves out the last tenth, counted in periods with a KPI:

```ts
export async function errors(engine: Engine, model: Model, run: Run, options: SampleOptions) {
  const inside = await engine.fit(model, run);
  const holdout = await engine.holdout(model);
  if (holdout === null) return { inside: inside.metrics.wmape, held: null };
  const before = await engine.sample(holdout.model, options).result;
  const held = await engine.holdoutFit(model, holdout, before);
  return { inside: inside.metrics.wmape, held: held.metrics.wmape };
}
```

A smaller error does not make the ROI right: a control that is the KPI again predicts best of all. Look at whether the ROI and the labels hold when a setting changes.

## Groups of channels

Many small channels are hard to tell apart, while the group they form may be clear. Two runs give the answer at three levels: all advertising, the groups, and the channels.

```ts
export async function byGroup(engine: Engine, model: Model, grouping: Grouping, options: SampleOptions): Promise<Layered> {
  const media = await engine.sample(mediaModel(model, grouping), options).result;
  const groups = await engine.sample(groupModel(model, grouping), options).result;
  return layered(media.results, groups.results, grouping);
}

// Of a model with the channels search, display, video and posts.
export const grouping: Grouping = { names: ["demand", "awareness"], groupOf: [0, 1, 1, -1] };
```

`groupOf` has the group of each channel, -1 for none. A channel's label is held to that of its group. When two channels of a group trade off (`trades_off`), read the ROI of the group rather than theirs. The levels come from different runs, so their numbers do not add up.

For a KPI that is a count without a value, make the prior of `countModel` again for the model of the groups, which has other channels.
