# Results and reliability labels

What a run says, how far to trust it, and what to do when a label is low.

- [The numbers](#the-numbers)
- [The label](#the-label)
- [The flags](#the-flags)
- [By month, or any span](#by-month-or-any-span)
- [By region](#by-region)
- [A full funnel](#a-full-funnel)
- [A JSON report](#a-json-report)
- [A table for a spreadsheet](#a-table-for-a-spreadsheet)

## The numbers

Every number is a `Summary`: `q50` is the middle, and `q05` to `q95` the 90% interval. An interval misses the truth about one time in ten even when all is well, so word it as an estimate.

```ts
import { type AnyModel, type ChannelResults, Engine, type GeoModel, monthSpans, type PreparedGeoTable, type PreparedTable, type Report, type Results, type Run, type SampleOptions, toCsv, toReport } from "mbt-mmm";

export function sentence({ name, roi, reliability }: ChannelResults): string {
  if (Number.isNaN(roi.q50)) return `${name} has no spend, so no ROI`;
  const range = `${roi.q05.toFixed(1)} to ${roi.q95.toFixed(1)}`;
  return `${name} returned about ${roi.q50.toFixed(1)} per unit spent (${range}), reliability ${reliability.label}: ${reliability.flags.join(", ") || "no reservations"}`;
}
```

| Of a channel | |
| --- | --- |
| `contribution` | what it brought over the data, in the units of the KPI |
| `roi` | the value it brought over its spend; NaN without spend |
| `share` | its contribution over the KPI |
| `marginalRoi` | the return of the last unit spent. **For the next budget this matters more than `roi`**: a channel can have paid off and be saturated |
| `responseCurve` | its contribution if its spend were multiplied by each of `results.multipliers` |

| Of the run | |
| --- | --- |
| `baseline`, `contributions` | period by period: what there would be without advertising, and what each channel adds. Together they are the fitted KPI |
| `baselineShare` | the share of the fitted KPI that the baseline gives |
| `run` | the divergent transitions, the amount of data, and the flags every channel takes |

The sum of several intervals is not the interval of the sum. For the ROI of all channels together read `layers.all.roi`.

## The label

`reliability.label` is `high`, `medium` or `low`, and `reliability.flags` says why. The engine answers however little data there is, so **a number without its label misleads**: show both, everywhere.

- `high`: nothing speaks against the number.
- `medium`: read the direction and the order of size, not the digits.
- `low`: do not decide on it. The number may come from the prior, the season or another channel.

The label judges what the data can show under this model. It cannot know of something that moved the KPI and is not in the data. `low` does not say that the channel has no effect.

Too few periods for the size of the model also give `low`, without a flag of a channel: `results.run.dataLevel` is then `low`. A longer history helps, and so does a model with fewer channels and controls.

## The flags

### On the data

| Flag | Label | What it says | What to do |
| --- | --- | --- | --- |
| `season_unchecked` | low | under two years of data, so nobody can tell the season from the advertising | add older data |
| `seasonal_overlap` | low | the channel follows the KPI's season, or runs in the same weeks every year under a KPI with a season, so either may have made the sales | run it for a while outside its season, or pause it within |
| `low_variation` | medium at most | its activity hardly changes, and what never changes cannot be measured | vary the spend; [the next experiment](planning.md#the-next-experiment) says by how much it would help |
| `few_active_periods` | medium at most | active in fewer than 8 periods | wait, or read it with its group |
| `collinear` | medium at most | it moves with another channel (`maxCorrelationWith`) | move one of the two alone, or read them as a [group](model.md#groups-of-channels) |
| `no_geo_variation` | medium at most | the regions all move alike, or the channel is national, so the regions add nothing | vary it by region |
| `no_search_volume` | medium at most | paid search without the search volume: demand moves both | add the search volume as a control with `searchVolume` |
| `demand_harvesting` | medium at most | searches for the brand or retargeting reach people already on their way to buy, so the effect tends to be overstated | compare regions or weeks with and without it |
| `reported_outcome` | low | its media is something the channel itself counts, such as conversions | use impressions, clicks or the spend |
| `reported_kpi` | low | the KPI is what the platforms count | use the business's own sales |
| `kpi_like_control` | low | a control is mostly the KPI again (`results.run.kpiLikeControls`) | leave the control out |
| `kpi_like_mediator` | low | a mediator is mostly the KPI again | leave the mediator out |

### On the result

| Flag | Label | What it says | What to do |
| --- | --- | --- | --- |
| `prior_dominated` | low | the data hardly moved the prior: the answer is what was assumed | get variation into the channel, or a prior from an experiment |
| `wide_interval` | low | the top of the interval is more than 6 times its bottom | as above |
| `moderate_interval` | medium at most | more than 3 times | as above |
| `small_effect` | low | under 2% of the KPI, which is hard to tell from noise | read it with its group |
| `negative_baseline` | low | the channels are given more than the whole KPI | look for a missing control, or a prior that is too high |
| `negative_own` | low | the channels are given more of a mediator than there is | check which channels move it (`movedBy`) |
| `daily_carryover` | low | a model of days follows an effect for about a week (`maxLag`, 8 days), so what comes later is left out and the effect is understated | read the channels from a weekly table; keep daily ones for [events](planning.md#the-evaluation-of-an-event), whose label it does not touch |
| `trades_off` | none | the data cannot say which of two channels of a group did it; set by `layered` | read the ROI of the group |

### On the sampler

| Flag | Label | What it says | What to do |
| --- | --- | --- | --- |
| `not_converged` | low | the chains do not agree yet (`rhat`, `essBulk`) | use the default sampler or more `draws`; if it stays, a simpler model |
| `divergent_transitions` | medium at most | the sampler lost its way a few times | a higher `targetAccept`, such as 0.995 |
| `many_divergent_transitions` | low | in 1% of the draws or more | the same, then a simpler model |

## By month, or any span

`spans` reads the run over parts of the data. `monthSpans` makes the months; a week belongs to the month of its Monday.

```ts
export async function monthly(engine: Engine, table: PreparedTable, model: AnyModel, run: Run) {
  const months = await engine.spans(model, run, monthSpans(table));
  return months.map(({ span, kpi, channels }) => ({
    month: span.name,
    kpi,
    channels: channels.map((c, i) => ({ name: model.channels[i].name, sales: c.contribution.q50, roi: c.roi.q50, label: c.label })),
  }));
}
```

- `contribution` is what falls in the span, the carryover of earlier spend included. Over all the months it adds up to the total, draw by draw.
- `activity` is what the spend of the span brought, its carryover into later months included. The ROI of the span is this over its spend.
- A span takes the channel's label in the run.

## By region

`geoResults` reads the run of a model of regions region by region, in the order of `table.geos`, over all the periods or a span.

```ts
export async function byRegion(engine: Engine, table: PreparedGeoTable, model: GeoModel, run: Run) {
  const regions = await engine.geoResults(model, run);
  return regions.map(({ kpi, channels }, g) => ({
    region: table.geos[g],
    kpi,
    channels: channels.map((c, i) => ({ name: model.channels[i].name, sales: c.contribution.q50, roi: c.roi.q50, above: c.above, label: c.label })),
  }));
}
```

- **The label is the region's own**: never above the channel's label in the run, and never `high`. One region has little data, and the model pulls its effect towards the others. Expect mostly `low`. On synthetic data a `medium` interval of a region missed the truth 13% of the time, against 5% for a `high` or `medium` of the country.
- `above` is the probability that the region's ROI is above the country's. Use it to compare, not two intervals side by side, and only where the label is `medium`: of the regions given 95% or more, 88% were above the country at `medium`, and 76% with the `low` ones.
- A channel with one national series has a contribution per region, and NaN as its spend, ROI and `above`: nobody knows what it spent in a region.
- The regions add up to the country, draw by draw. The middles (`q50`) and the ends of the intervals do not.
- It takes a moment: about 3 seconds for 47 regions, 104 weeks and 4 channels on a laptop, and more with more channels. Other calls of the same engine wait for it.
- Do not move a budget to the region with the highest ROI on this alone: the highest of many estimates is often the one most overstated.

## A full funnel

With mediators, the numbers of a channel are of its **total** effect. `parts` has the direct part and the part through each mediator, null where the channel does not move it, each with its own label. `results.mediators` has what each mediator brings without the advertising (`own`), which counts with the baseline.

`run.mediators[j].results` is the model of a mediator by itself: what moves the searches, in searches.

When one mediator moves another, such as searches that bring visits, the split between the two is a rough guide only.

## A JSON report

`toReport` gives a run as one JSON object that is read without the table, the model or this package: to draw charts from, to keep, to send to another program, or to have an AI assistant comment on it.

```ts
export async function report(engine: Engine, table: PreparedTable, model: AnyModel, run: Run, options: SampleOptions): Promise<Report> {
  const spans = await engine.spans(model, run, monthSpans(table));
  const reallocation = await engine.reallocate(model, run);
  return toReport({ table, model, run, options, spans, reallocation });
}
```

```jsonc
{
  "schemaVersion": 1,
  "engineVersion": "…",
  "sampler": { "seed": 1, "chains": 4, … },
  "data": { "period": "week", "periods": 156, "start": "2023-12-04", "end": "2026-11-29", "gaps": [], "kpi": 232220, "spend": 27016.5, … },
  "run": { "dataLevel": "medium", "divergent": 0, "flags": [], … },
  "total": { "roi": { "mean": 2.00571, "q05": 1.28845, "q50": 1.90859, "q95": 3.07842 }, "label": "low", "baselineShare": { … } },
  "channels": [{ "name": "search", "label": "low", "flags": ["seasonal_overlap"], "spend": 15855.2, "contribution": { … }, "roi": { … }, "responseCurve": [ … ], … }, … ],
  "groups": [],
  "mediators": [],
  "spans": [{ "name": "2023-12", "start": "2023-12-04", "kpi": 5843.36, "baseline": { … }, "channels": [ … ] }, … ],
  "periods": [{ "start": "2023-12-04", "recorded": true, "kpi": 1444.51, "baseline": { … }, "channels": [ … ] }, … ],
  "reallocation": { "budget": 27016.5, "periods": null, "uplift": { … }, "channels": [ … ] },
  "forecast": null,
  "explanations": [{ "code": "seasonal_overlap", "says": "The channel follows the season of the KPI, or runs in the same weeks every year, so the season may have made the sales." }]
}
```

- **Every key is always there.** A number there is none of, such as the ROI of a channel without spend, is null. `spans`, `groups`, `reallocation` and `forecast` are empty or null unless given.
- **A summary**: `periods: false` leaves out the run period by period, most of the size (about 100 KB for three channels over three years, 6 KB without periods and spans).
- **An analysis by group** ([Models and priors](model.md#groups-of-channels)): give the run of the channels, and what `layered` returned as `layers`. The channels then have the labels the groups lowered, `groups` has the groups with their reasons, and `total` is that of the run of the groups.
- **Gaps in the sales**: `data.gaps` has their dates, `recorded` is false in those periods and their `kpi` null, and `data.kpi` is the sum of the periods with a record. A `share` is of the sales of all periods, with the gaps at the average of the others.
- Estimates are rounded to 6 significant digits. A model of regions gives the numbers of the country, and `data.regions` names the regions.
- `explanations` says in English what the flags in the report mean. An application in another language maps the codes itself.
- `schemaVersion` goes up when a change breaks a reader; new keys may come without it.
- **It holds sales and spend** by period and the names of the channels: treat it as the data itself. The package sends it nowhere.

## A table for a spreadsheet

`toCsv` writes a table that spreadsheets read as UTF-8, and keeps a name that starts like a formula from being run as one.

```ts
export function table(results: Results): string {
  const rows = results.channels.map(({ name, contribution, roi, reliability }) => [name, contribution.q50, roi.q05, roi.q50, roi.q95, reliability.label, reliability.flags.join(" ")]);
  return toCsv([["channel", "contribution", "roi_5", "roi_50", "roi_95", "reliability", "reasons"], ...rows]);
}
```
