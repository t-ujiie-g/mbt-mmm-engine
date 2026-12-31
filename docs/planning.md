# Planning

What a run says about spend that has not happened. Everything here reads the draws of a run with its model, without sampling again, but for the evaluation of an event.

- [Trying amounts](#trying-amounts)
- [The return of a month](#the-return-of-a-month)
- [Splitting a budget](#splitting-a-budget)
- [A forecast](#a-forecast)
- [The next experiment](#the-next-experiment)
- [The evaluation of an event](#the-evaluation-of-an-event)

**The further a plan is from what was done, the more it rests on the form of the model.** The results of a reallocation and of a forecast carry no label of their own: show the labels of the channels beside them, and do not build a plan on a channel that is `low`.

## Trying amounts

What if a channel had spent more, or less, in some of the periods of the data? `periodTrial` takes one multiplier per channel, and `periodCurves` gives whole curves.

```ts
import { type AnyModel, Engine, type EventEvaluation, type Forecast, type GeoModel, type GeoSeries, type Model, modelOf, monthSpans, nextMoveLabel, type PreparedTable, type Reallocation, type Run, type SampleOptions } from "mbt-mmm";
import { sourcesOf } from "./data.ts";

export async function moreSearch(engine: Engine, model: AnyModel, run: Run, periods: number[]) {
  const multipliers = model.channels.map((c) => (c.name === "search" ? 1.2 : 1));
  const { channels, total } = await engine.periodTrial(model, run, periods, multipliers);
  const search = channels.find((c) => model.channels[c.channel].name === "search")!;
  return { change: total, label: search.label, seen: search.multiplier <= search.boundary };
}
```

- `periods` are places in the table, from 0. Give several months at once rather than adding their results: the carryover of one reaches the next.
- `change` is against what was spent, and `total` that of all channels together.
- `boundary` is the multiplier up to which the data has seen such spend. Past it, draw a curve dotted and say so.
- A channel without spend is not among the results, so find a channel by its `channel`, not by its place.

## The return of a month

What did all the advertising of a month return, and what would 20% more of it have returned? `periodTotals` takes several sets of periods at once and multiplies the spend of every channel in a set by the same number.

```ts
export async function returns(engine: Engine, table: PreparedTable, model: AnyModel, run: Run) {
  const months = monthSpans(table);
  const sets = months.map(({ first, periods }) => Array.from({ length: periods }, (_, k) => first + k));
  const totals = await engine.periodTotals(model, run, sets, [1, 1.2]);
  return totals.map(({ spend, total, roas, marginal, label }, i) => ({ month: months[i].name, spend, brought: total[0], more: total[1], roas: roas[0], next: marginal[0], label }));
}
```

- `total`, `roas` and `marginal` have one summary per multiplier. **Do not add the intervals of the channels to get that of the total**: it is narrower, and this one is right.
- `roas` is what the spend returned, and `marginal` what the next unit of it would, spread over the channels as the spend is.
- `label` is the lowest label of the channels in the set.
- Each set stands by itself: in each, only its own spend changes. A set without spend has `spend` 0, `label` null and NaN for the rest.

## Splitting a budget

`reallocate` gives the split that brings the most KPI for a total, over the length of the data or over the `periods` you give.

```ts
export async function split(engine: Engine, model: AnyModel, run: Run): Promise<Reallocation> {
  const lower = model.channels.map(() => 0.8);
  const upper = model.channels.map((c) => (c.name === "video" ? 1 : 1.5));
  return engine.reallocate(model, run, { lower, upper });
}
```

- `budget` is the present total unless given. `lower` and `upper` are multiples of each channel's present share of the budget, 0.7 and 1.3 by default.
- **Keep the bounds near what was done.** The best split often sits at a bound: read it as a direction, move some of the way, and measure again.
- `uplift` is what the new split brings over the present one. An interval that holds 0 says that the data does not show a gain.
- The spend keeps its pattern over time; only its size changes.
- Where `spendAfter / spendBefore` passes a channel's `boundary`, the data has not seen such spend: say so, as for [amounts tried](#trying-amounts). Over the whole data `boundary` is 1.

For the budget of a month, or of the busy months together, give their periods. Only that spend moves, and every number, the uplift and the carryover it leaves included, is of those periods:

```ts
export async function splitMonth(engine: Engine, table: PreparedTable, model: AnyModel, run: Run, month: string): Promise<Reallocation> {
  const { first, periods } = monthSpans(table).find((m) => m.name === month)!;
  return engine.reallocate(model, run, { periods: Array.from({ length: periods }, (_, k) => first + k) });
}
```

- `periods` are places in the table, from 0, each once. A channel without spend in them stays at 0.
- The advertising before the first period of the KPI (`mediaHistory`) moves with the whole data, but not with `periods`, so giving every period is not quite the same as giving none when there is some.

## A forecast

`forecast` takes a plan for the periods after the data: the variable of every channel in every period, in the units of the data (`media` of the model: spend, impressions, or reach), and the controls.

```ts
export async function sameAgain(engine: Engine, model: Model, run: Run, horizon: number): Promise<Forecast> {
  const last = (series: ArrayLike<number>) => Array.from(series).slice(-horizon);
  return engine.forecast(model, run, {
    horizon,
    media: model.channels.map((c) => last(c.media)),
    frequency: model.channels.map((c) => (c.frequency === null ? null : last(c.frequency))),
    controls: model.controls.map(() => null),
    noiseSeed: 1,
  });
}
```

- A control that is `null` is assumed at its mean. Give the values of what is planned, such as a sale.
- `expected` is the average outcome. `predicted`, given with a `noiseSeed`, adds the noise of single periods: compare it, not `expected`, with what then happens.
- `uplift` is what all channels bring over the plan, and `channelTotals` what each does.
- The trend stays at its last level, so a forecast of many months assumes that nothing else changes.
- For a model of regions the plan is the country's, shared out as in the data. A control with a series per region is always `null`.

## The next experiment

For a channel that cannot be told apart, the remedy is usually to change its spend for a while. `nextMoves` says before the test how much a plan would narrow each interval, so that several can be compared.

```ts
export async function testOnSearch(engine: Engine, model: Model, run: Run) {
  const horizon = 12;
  const at = model.channels.findIndex((c) => c.name === "search");
  const mean = (series: ArrayLike<number>) => Array.from(series).reduce((a, b) => a + b, 0) / series.length;
  const flat = (level: number) => new Array<number>(horizon).fill(level);
  const steady = {
    horizon,
    media: model.channels.map((c) => flat(mean(c.media))),
    frequency: model.channels.map((c) => (c.frequency === null ? null : flat(mean(c.frequency)))),
    controls: model.controls.map(() => null),
    seed: 1,
  };
  // Four weeks off, then four at twice the spend.
  const pulsed = steady.media[at].map((level, t) => (t < 4 ? 0 : t < 8 ? 2 * level : level));
  const moves = await engine.nextMoves(model, run, [steady, { ...steady, media: steady.media.map((m, i) => (i === at ? pulsed : m)) }]);
  const own = run.results.channels[at].reliability.label;
  return moves.map((move) => ({ narrower: 1 - move.ratio[at], label: nextMoveLabel(own, move) }));
}
```

- `ratio` is the width of the interval after the plan over before, on the log scale: 0.8 is a fifth narrower.
- Compare each plan with the steady one, which gains something from the added weeks alone.
- `nextMoveLabel` gives the label of the prediction. `few_effective_draws` says that the prediction rests on too few of the draws, and `form_changes` that the added periods would change the model itself (they complete its first year).

For a model of regions the plan is given region by region, so that a channel can be paused in some of them:

```ts
export async function pauseInHalf(engine: Engine, model: GeoModel, run: Run, channel: number) {
  const horizon = 12;
  const mean = (row: ArrayLike<number>) => Array.from(row).reduce((a, b) => a + b, 0) / row.length;
  const steady = (row: ArrayLike<number>) => new Array<number>(horizon).fill(mean(row));
  // One series per region, or one for the country where the model has no more.
  const media: GeoSeries[] = model.channels.map(({ media }) => (isPerRegion(media) ? media.map(steady) : steady(media)));
  const paused = media.map((rows, i) => (i === channel && isPerRegion(rows) ? rows.map((row, g) => (g % 2 === 0 ? new Array<number>(horizon).fill(0) : row)) : rows));
  const frequency = model.channels.map(({ frequency }) => frequency && (isPerRegion(frequency) ? frequency.map(steady) : steady(frequency)));
  const controls = model.controls.map(() => null);
  const moves = await engine.nextMoves(model, run, [media, paused].map((plan) => ({ horizon, controls, media: plan, frequency })));
  return moves.map((move) => ({ narrower: 1 - move.ratio[channel], label: nextMoveLabel(run.results.channels[channel].reliability.label, move) }));
}

const isPerRegion = (series: GeoSeries): series is ArrayLike<number>[] => typeof series[0] === "object";
```

- `ratio` is still about the effect in the country, not in a region.
- The label is at most `medium` (`several_geos`): read the ratio as a direction, not as a promise. On synthetic data most channels said to narrow by a fifth or more did narrow, and those that did not had a strong season that differs by region.
- `effectiveDraws` is NaN: this prediction uses all the draws and simulates nothing, so it takes no `seed`.
- A plan has at most `LIMITS.maxGeoPlan` (4,000) regions times periods; past it the call rejects with a `RangeError`. The time grows fast with that number: about 4 seconds a plan for 47 regions and 26 weeks on a laptop, 13 for 52 weeks, and half a minute at the limit. Other calls of the same engine wait for it.
- A model of regions with mediators rejects with a `GeoModelError`.

## The evaluation of an event

What did a sale bring? `evaluateEvent` fits a model on the days before the event and compares the event's days with what that model expects without it. It needs daily data, a year of it before the event for a label above `low`, and no [gap](data.md#gaps-in-the-sales) in the sales.

```ts
const day = (date: string) => Date.parse(date) / 86_400_000;

export async function sale(engine: Engine, csv: Uint8Array, from: string, to: string, options: SampleOptions): Promise<EventEvaluation> {
  const table = await engine.prepare({
    sources: await sourcesOf(engine, csv, { kpi: "kpi", search: "spend", social: "spend" }),
    channels: ["search", "social"].map((name) => ({ name, spend: [name] })),
    intervals: [{ name: "sale", ranges: [{ first: day(from), last: day(to) }] }],
    daily: true,
  });
  const event = { first: table.starts.indexOf(day(from)), days: day(to) - day(from) + 1 };
  const own = table.controls.findIndex((c) => c.name === "sale");
  return engine.evaluateEvent(modelOf(table), event, { seed: options.seed, own, after: 7, sampler: options, checkSampler: options });
}
```

Leave `sampler` and `checkSampler` out to use the defaults, which the label was calibrated with. An evaluation is up to five runs, so it takes a few times as long as one.

- `event.multiplier` is the KPI over what it would have been, and `event.uplift` the difference. **Both are of the event and of the advertising added for it, together.**
- `after` reads the days that follow: a dip there says that sales were brought forward.
- `own` names the event's own declared period. When it has earlier dates too (last year's sale), `againstEarlier` compares the event with those.
- `declared` lists the other special days, so that the checks keep clear of them.
- `columns` names controls that may have moved because of the event, such as page views. Those that did are in `movedControls`; leave them out if the event caused them.
- Mediators are not read.
- For files with regions, prepare them with `prepareGeo` and `country: true`.

The label comes from **check windows**: up to four stretches of the same length before the event, evaluated in the same way. Nothing happened there, so their multiplier should be near 1.

| Flag | Label | What it says |
| --- | --- | --- |
| `short_history` | low | under a year of days before the event, so no season |
| `check_windows_off` | medium at most, low from two windows | the model also sees an effect where there was none |
| `check_windows_wide` | medium at most | the days jump too much for the check to say anything |
| `no_check_windows` | medium at most | no room for a check: it takes a year of days before a window |
| `kpi_like_control` | low | a control is mostly the KPI again |
