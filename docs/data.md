# Preparing the data

From files or JSON rows to the table a model is made of. A **source** is one numeric column with the dates of its rows and a role; `engine.prepare` puts the sources on common periods, weeks by default, and checks them.

- [Reading a file](#reading-a-file)
- [Rows of JSON, Excel and other formats](#rows-of-json-excel-and-other-formats)
- [Roles](#roles)
- [Channels](#channels)
- [Controls and declared periods](#controls-and-declared-periods)
- [Gaps in the sales](#gaps-in-the-sales)
- [Long files](#long-files)
- [What to check in the table](#what-to-check-in-the-table)
- [Regions](#regions)
- [Mediators](#mediators)
- [When something is refused](#when-something-is-refused)

## Reading a file

The engine keeps the file read last, and reads its columns by their name or their position (from 0). A name that stands twice in the header needs the position. Each file has one date column.

```ts
import { EncodingError, Engine, EngineError, FileTooLargeError, type PreparedTable, type Role, type Source } from "mbt-mmm";

export async function sourcesOf(engine: Engine, csv: Uint8Array, roles: Record<string, Role>): Promise<Source[]> {
  await engine.readCsv(csv);
  return sourcesOfColumns(engine, roles);
}

async function sourcesOfColumns(engine: Engine, roles: Record<string, Role>): Promise<Source[]> {
  const { days, granularity, badRows } = await engine.readDates("date");
  if (granularity === null) throw new Error(`these rows have no date: ${badRows.join(", ")}`);
  const sources: Source[] = [];
  for (const [name, role] of Object.entries(roles)) {
    const { values, badCount } = await engine.readNumbers(name);
    if (badCount > 0) throw new Error(`"${name}" has ${badCount} cells that are not numbers`);
    sources.push({ name, role, granularity, days, values });
  }
  return sources;
}
```

- **Encoding and delimiter** are detected (UTF-8, UTF-16 with a byte-order mark, Shift_JIS; comma, tab, semicolon) and can be given: `readCsv(bytes, { encoding: "shift_jis", delimiter: "\t" })`.
- **Dates** are days (`2026-01-05`, `2026/1/5`, `20260105`, `2026年1月5日`) or months (`2026-01`). `granularity` is `day`, `week` or `month`, and null when a cell is not a date or the column mixes days and months. Days are counted from 1970-01-01: `new Date(day * 86_400_000)`.
- **Numbers** may have thousands separators, a currency sign, `%` or `円`. A cell that is not a number is counted in `badCount`, never read as 0; `badRows` has the first 20 of the rows, the first data row being 1. A blank cell is NaN and is not counted.
- `preview` gives the first rows as text (20 unless told, `Infinity` for all), for a screen that asks for the role of each column.

## Rows of JSON, Excel and other formats

`readRows` takes rows instead of a file: objects of names and values, as an API or a database gives them. What follows is the same, long tables and regions included.

```ts
export async function sourcesOfRows(engine: Engine, rows: object[], roles: Record<string, Role>): Promise<Source[]> {
  await engine.readRows(rows); // [{ date: "2026-01-05", kpi: 1200, search: 300 }, …]
  return sourcesOfColumns(engine, roles);
}
```

- A value is text, read as a cell of a file is, a number, a boolean (1 or 0) or a `Date`. `null`, `undefined`, `NaN` and a name that a row does not have are blank.
- A `Date` is a day: that of UTC when it is midnight there, else that of the machine's own time zone, where the last minute of a day counts as the next (some readers of Excel files are seconds off). A text with a time other than 0:00 is not a date, so convert a time stamp to the day it means first.
- An object or a list as a value is a `TypeError`: flatten nested JSON first.
- The limits are those of a file (`LIMITS`), and a refusal has the same `code` and `detail`.

**Excel, Parquet and other formats** are not read by this package, which has no dependencies. Any library that gives rows as objects will do. With [SheetJS](https://docs.sheetjs.com/), for instance:

```js
const book = XLSX.read(await file.arrayBuffer(), { cellDates: true });
await engine.readRows(XLSX.utils.sheet_to_json(book.Sheets[book.SheetNames[0]]));
```

**Series that are arrays already** need no reading: a source takes `days`, whole days since 1970-01-01, and `values`, numbers with null for a blank.

## Roles

| Role | What the column is | Blank cells and missing dates |
| --- | --- | --- |
| `kpi` | sales, or a count such as orders: exactly one source | refused, or a gap from 14 days on ([below](#gaps-in-the-sales)) |
| `spend` | what a channel cost | no activity |
| `media` | another measure of a channel: impressions, clicks, posts | no activity |
| `reach`, `frequency` | the people reached in a period, and how often on average | no activity |
| `control` | what moves the KPI and is not advertising: price, promotions, search volume | refused |
| `mediator` | a count between the advertising and the KPI: branded searches, visits | refused |

**A column made from the KPI is not a control.** Units sold beside sales, or orders beside revenue, would take the effect of the advertising into themselves. `engine.controlCorrelations(kpi, controls)` finds them before a run ([Models and priors](model.md#checking-the-data-before-a-run)).

## Channels

A channel names the sources it is made of, and those decide how it is modelled.

| The channel has | Its shape over time comes from | It is measured by |
| --- | --- | --- |
| `spend` | the spend | its ROI |
| `spend` and `media` | the media; the spend gives the total | its ROI |
| `spend`, `reach` and `frequency` | the reach, with saturation on the frequency | its ROI |
| `media` alone, or `reach` and `frequency` alone | the media, or the reach | its share of the KPI: without spend there is no ROI |

```ts
export async function prepareWeekly(engine: Engine, csv: Uint8Array): Promise<PreparedTable> {
  const sources = await sourcesOf(engine, csv, {
    kpi: "kpi",
    search: "spend",
    display_spend: "spend",
    display_impressions: "media",
    video_spend: "spend",
    video_reach: "reach",
    video_frequency: "frequency",
    posts: "media",
    promo: "control",
  });
  return engine.prepare({
    sources,
    channels: [
      { name: "search", spend: ["search"], kind: "search" },
      { name: "display", spend: ["display_spend"], media: ["display_impressions"] },
      { name: "video", spend: ["video_spend"], reach: "video_reach", frequency: "video_frequency" },
      { name: "posts", media: ["posts"] },
    ],
    controls: [{ source: "promo" }],
    intervals: [{ name: "store renewal", ranges: [{ first: day("2024-09-02"), last: day("2024-09-15") }] }],
  });
}

const day = (date: string) => Date.parse(date) / 86_400_000;
```

- Only `sources` is required, and the `name` of a channel: what is left out is empty or false.
- Several `spend` sources, or several `media` sources, are summed: one medium exported by account or by year.
- `kind` is any text. Three kinds change a label: `search` without a control of the search volume, `brand_search` and `retargeting` ([the flags](results.md#the-flags)).
- `outcome: true` says that the channel's media is something the channel reports, such as conversions a platform counts. Its label is then `low`.
- `kpiOutcome: true` says the same of the KPI itself: conversions of the platforms added up, not the business's own sales.

## Controls and declared periods

A control is summed over a period, or averaged with `mean: true`, as a price or a temperature is. `searchVolume: true` marks the volume of search queries.

`intervals` are periods entered by hand, such as a sale or a closure. Each name becomes a control whose value is the share of the period's days it covers, first and last day included. Give the same name several ranges when it comes back every year.

## Gaps in the sales

A system change or a closed branch can leave weeks without a figure of the sales. A run of at least `LIMITS.minGapDays` (14) days in a row without one is a gap; a shorter one is refused, since it is more likely a mistake in the file.

- The periods a gap touches stay in the table with `recorded` false and a `kpi` of NaN, and `gaps` has the first and last day of each. Show them: a file cut short looks the same.
- `modelOf` gives the flags to the model. It learns from the periods with a record alone, while the advertising in the gap still counts: its carryover reaches the weeks after, its spend is in the ROI, and the results estimate what it brought.
- **0 is a figure, blank is none.** Weeks written as 0 because nothing was recorded are read as weeks without sales: blank them first.
- A control or a mediator needs a value in the gap too.
- In a model of regions a gap is what every region lacks, and `recorded` holds for all of them. Days that only some lack are refused (`missing_kpi`, with the region in `detail.geos`): correct the file, leave those regions out, or sum all to the country (`country: true`), where 14 such days in a row are a gap.
- Not for the evaluation of an event: evaluate it on dates with every day recorded.

## Long files

Exports of ad platforms have a row per day and campaign. `split` makes a series of each value of a column, and `groups` puts several campaigns in one channel. `splitValues` lists the values with their totals, for a screen that asks for the groups.

```ts
export async function campaignSources(engine: Engine, csv: Uint8Array, groups: [campaign: string, channel: string][]): Promise<Source[]> {
  await engine.readCsv(csv);
  const { days, granularity } = await engine.readDates("date");
  if (granularity === null) throw new Error("the date column has cells that are not dates");
  const { values, badCount } = await engine.readNumbers("cost");
  if (badCount > 0) throw new Error(`the cost has ${badCount} cells that are not numbers`);
  const listed = await engine.splitValues("campaign", values);
  console.log(listed.names.map((name, i) => `${name}: ${listed.totals[i]}`));
  const split = await engine.split("campaign", days, values, groups);
  return split.names.map((name, i) => ({ name, role: "spend", granularity, days: split.days, values: split.series[i] }));
}
```

A value that `groups` does not name is a channel of its own. The sources go into `prepare` beside those of the sales file.

## What to check in the table

`prepare` refuses what cannot be modelled and reports the rest. An application should show these:

| Field | What it says |
| --- | --- |
| `period`, `starts` | the periods: the coarsest granularity among the sources, never finer than a week unless `daily` is set, which is for [events](planning.md#the-evaluation-of-an-event): it makes every channel's label `low` ([`daily_carryover`](results.md#on-the-data)) |
| `gaps`, `recorded` | the dates without the KPI, and per period whether it has one |
| `droppedDays` | days of a source outside the periods that every source covers |
| `leftOut` | channels without any activity in those periods; they are not in the table |
| `spread` | sources whose weeks or months were spread evenly over their days |
| `overlapDays` | days that two summed sources both cover: right for two accounts, wrong for one export given twice |
| `channels[].deliveryWithoutSpend` | periods with media and no spend: a missing invoice makes the ROI too high |
| `channels[].spendWithoutDelivery` | the reverse |

The activity of a channel before the first period of the KPI is kept (`mediaHistory`) and used for its carryover, so leave it in the file.

## Regions

`prepareGeo` takes sources with the region of each row (`geos`, from `engine.readGeos`) and gives a table with a series per region; [the README](../npm/README.md#one-series-per-region) has an example.

- The regions are those of the KPI. A source without `geos` is national.
- `population` is needed for two or more regions, with a row for each.
- `groups` puts regions together before anything else: prefectures into sales areas, say. A model takes at most `LIMITS.maxGeos` (50) regions, and its time grows with their number.
- `country: true` sums the files to one national series. The evaluation of an event needs it.
- `splitGeos` is `split` for a file with a region column; each of its `series` goes into a source as it is.
- `absentGeos` lists the regions a channel's file has no row of. They count as no activity, which is wrong when the file was cut short.
- `ignoredPopulation` lists the rows of the population table for regions the KPI does not have.

`isGeoTable` tells whether the result is a table of regions or a national one, and `modelOf` takes either.

## Mediators

A mediator is a count that advertising moves on its way to the KPI; [the README](../npm/README.md#a-full-funnel) has an example. `movedBy` names the channels that move it. With `null` they are all but those of the kinds `brand_search` and `retargeting`, which reach people who were already looking.

Give a series the role `mediator` or `control`, not both: as a control it hides what the advertising did through it. A rate or a survey in percent is not a count and cannot be a mediator.

## When something is refused

A file or a table that cannot be used rejects with an `EngineError`, whose `detail` says what and where. A file that is too large rejects with a `FileTooLargeError`, and one that is not text in its encoding with an `EncodingError`.

```ts
export function explain(error: unknown): string {
  if (error instanceof FileTooLargeError) return "The file is too large.";
  if (error instanceof EncodingError) return `The file is not ${error.encoding} text: choose another encoding.`;
  if (!(error instanceof EngineError) || error.detail === null) return String(error);
  if ("line" in error.detail) return `${error.detail.kind}, line ${error.detail.line}`;
  const { kind, source, days, count } = error.detail;
  const dates = days.map((d) => new Date(d * 86_400_000).toISOString().slice(0, 10));
  return `${kind}: ${source}, ${count} dates (${dates.join(", ")})`;
}
```

### A file (`code` is `csv`)

| `kind` | Why |
| --- | --- |
| `too_large`, `too_many_rows`, `too_many_columns`, `too_many_cells`, `field_too_long` | over a limit of `LIMITS` |
| `no_rows` | nothing under the header |
| `extra_cells` | a row with more cells than the header: often a comma inside a number without quotes |
| `unclosed_quote`, `after_quote` | quotes that do not match |
| `unsupported_delimiter` | a delimiter other than a comma, a tab or a semicolon |

### A table (`code` is `prepare`)

| `kind` | Why, and what to do |
| --- | --- |
| `no_kpi` | there is not exactly one `kpi` source |
| `missing_kpi`, `missing_control`, `missing_mediator` | blank cells or missing dates, which are never guessed: fill them in the file, or leave the control out. For the KPI of a national model, only runs under 14 days |
| `duplicate_date` | two rows for one period: a long file needs `split`, or `readGeos` |
| `mixed_dates` | days and months in one column |
| `too_few_periods` | the sources have fewer than `LIMITS.minPeriods` (8) periods in common with a KPI |
| `negative` | a spend, a measure of media or a mediator below 0, often a refund |
| `spend_all_zero` | a channel with activity whose spend is 0 throughout: remove its spend column |
| `reach_finer_than_period`, `reach_off_period` | reach does not add up over days: export it per week (Monday to Sunday) or month, or use the impressions as `media` |
| `reach_without_frequency` | one of the two is 0 where the other is not |
| `not_daily` | `daily` with a source that is not daily |
| `bad_interval` | a declared period that ends before it starts, or outside the years read |
| `blank_split_value`, `too_many_split_values` | a row without a campaign name, or more channels than `LIMITS.maxSplitChannels` (50): use `groups` |
| `unknown_source`, `bad_channel`, `bad_source`, `bad_mediator` | the specification does not fit together: a name that is not there, a channel without a column, two channels of one name |
| `constant_mediator` | a mediator that never changes: nothing can be learnt from it |
| `too_large` | a number too large to add up |
| `kpi_without_geo` | a file of the KPI without regions beside others with them |
| `unknown_geo`, `blank_geo` | a region the KPI does not have, or a row without one: check the spelling, `detail.geos` has the names |
| `too_many_geos` | more than `LIMITS.maxGeos` (50) regions: use `groups` |
| `missing_population`, `bad_population` | a region without a population, or one that is blank, not above 0 or given twice |
| `mixed_geo_channel` | a channel with a spend per region and national media |
| `geo_periods_differ` | the regions do not cover the same periods |
