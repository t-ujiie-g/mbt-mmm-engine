# Changes

The MoonBit module `t-ujiie-g/mbtmmm_engine` and the npm package `mbt-mmm` share a version. Until 1.0, a change that breaks code, or that gives other draws for the same data, settings and seed, raises the minor version.

## 0.4.0

More from a model of geos: a KPI with gaps, the results of each geo, and the next move. The same data, settings and seed give the same draws as 0.3.1.

Changes that may need a change of yours:

- `PreparedGeoTable` has the new required fields `recorded` and `gaps`, and its `kpi` may be NaN: skip those periods in a chart or a sum.
- `NextMoveFlag` has the new value `several_geos`, and the `effectiveDraws` of a `NextMove` may be NaN. In the MoonBit module, `next_move_flags` takes `several_geos`.
- `forecast` and `nextMoves` refuse a plan without the `frequency` of a channel of reach and frequency (`RangeError`, naming the channel). It was read as a frequency of 0, and the channel brought nothing.
- The `share` of a span whose KPI sums to 0 is NaN, where it was infinite.
- `missing_kpi` names the first day without a KPI outside the gaps, where it could name a day inside one.
- `evaluateEvent` refuses a `sampler`, `checkSampler` or `seed` it cannot use before its first run, and a `checkSampler` with some of its fields takes the others from the default of the check windows, not of a run.
- `prepareGeo` refuses geos of a source that are not places in its names (`TypeError`).
- Priors and a `config` whose numbers overflow (a very large `roiMu` or `slopeMu`, a `seasonSd` near 0) are refused, where the run gave no usable number.

New:

- A model of geos takes a KPI with gaps, as a national one does, where `prepareGeo` refused them (`missing_kpi`): days that every geo lacks, 14 or more in a row. Days that only some geos lack are still refused. `modelOf` gives `recorded` to the `GeoModel` (`GeoData.recorded` in the MoonBit module).
- `Engine.geoResults` gives what a run says about each geo, over all the periods or a span: its KPI and baseline, and per channel the spend, the contribution, the ROI and the probability that the ROI is above the country's. The labels are the geo's own, at most `medium`. A national channel has a contribution alone. In the MoonBit module: `@post.geo_results` and `@reliability.geo_label`.
- `Engine.nextMoves` takes a model of geos, with a plan per geo (`GeoNextMovePlan`), where it rejected with `GeoModelError`; it still does with mediators. The prediction is of the country, from a calculation of its own, and at most `medium`: `NextMoveFlag` has the new value `several_geos`, and `effectiveDraws` is NaN. A national model has the results it had. A plan has at most 4,000 geos times periods (`LIMITS.maxGeoPlan`). In the MoonBit module: `@post.geo_next_move`, `NextMoveFlag::SeveralGeos`.

Fixed:

- `sampling.cancel()` during the summary of a run rejects at once, where it waited for the summary.
- A call whose message cannot be sent to the worker rejects and leaves nothing waiting.
- A model wrapped in the proxies of a UI framework can be sent whole: its priors, flags and `config` too.
- A build that is refused leaves no earlier model to read results from.
- `readRows` keeps the day of a `Date` that is some seconds before its local midnight, as some readers of Excel files give it.

## 0.3.1

A fix to the KPI of a span. The same data, settings and seed give the same draws as 0.3.0.

- `spans` gives NaN as the KPI of a span without any recorded period, as its type says, where it gave 0. `toReport` writes it as null.

## 0.3.0

Data with periods without a record of the KPI, a label for models of days, and what the channels bring together, or should spend, over any periods. The same data, settings and seed give the same draws as 0.2.0.

Changes that may need a change of yours:

- A blank or missing KPI for 14 days in a row or more is a gap in the record, where `prepare` refused it with `missing_kpi`. `PreparedTable.kpi` is NaN there: show `gaps`, and skip those periods in a chart or a sum.
- A model of days (one of more than 53 periods in a year) makes every channel `low`, with the new flag `daily_carryover`: effects are followed for 8 days only, and labels that said `high` were mostly wrong. The label of `evaluateEvent` does not change.
- In TypeScript, `Flag` has a new value, which a complete record of the flags needs too; `PreparedTable` and `Reallocation`, `ChannelReallocation` and the `data`, `periods` and `reallocation` of `Report` have new required fields. In the MoonBit module, `Flag` has `DailyCarryover`, `holdout_length` takes which periods have a record in place of their number, and `@transform.WEEKDAYS` is no longer public.
- Inputs that were read as something else are refused:
  - a null or text in a control, a spend, a variable, media before the KPI or a plan, which was read as 0 (`EngineError`, `data` or `plan`);
  - a national series longer or shorter than the KPI, which passed when another made up for it, and a number of knots, `fourierOrder`, `maxLag` or `firstWeekday` that is not a whole number (`RangeError`);
  - in `reallocate`, bounds that are not one per channel, a budget that is not a number, and steps that are not a whole number (`RangeError`), more than 100,000 steps, and no draws (`EngineError`, `plan`);
  - in `spans`, `periodCurves`, `periodTotals`, `periodTrial`, `holdoutFit` and `layered`, a run of another model (`RangeError`).
- `evaluateEvent` rejects with `CancelledError` when its signal aborts after its last run too.

New:

- `Model.recorded` says in which periods the KPI has a record. The model learns from those alone, and the advertising of the others still counts. `modelOf` sets it from the table's `recorded`.
- `Engine.periodTotals` gives what the channels bring together over each of several sets of periods, with its return and that of the next unit (`period_totals` in the MoonBit module).
- `Engine.reallocate` takes `periods`, to split the budget of a month or of any periods (`reallocate_periods` in the MoonBit module). Its result says in `periods` which they were, and per channel in `boundary` how far the data has seen such spend; `toReport` keeps both.
- `controlCorrelations`, `calendarShares`, `seasonOverlaps` and `recurringPeaks` take `recorded`, and read a KPI that is NaN or null as one without a record.
- `toReport` gives `data.gaps`, and `recorded` in each period.
- `LIMITS.minGapDays`, and in the MoonBit module `recorded` of the functions that build a model and of the checks of the data, `MIN_GAP_DAYS`, `@reliability.daily_flags` and `@post.MAX_REALLOCATION_STEPS`.

## 0.2.0

JSON in and out: rows of JSON as input, and a run as one JSON report. The same data, settings and seed give the same draws as 0.1.0, but the labels of some channels change.

Changes that may need a change of yours:

- `seasonal_overlap` reads the season of a channel in another way: it is raised by the correlation of the channel in one year with the KPI in the others, or by its calendar share from 0.6 on (0.4 before). Channels whose spend follows the season with much noise were `high` with an overstated ROI.
- In `LIMITS`, `kpiSeasonShare`, `channelSeasonShare` and `seasonCorrelation` replace `seasonOverlap`; in the MoonBit module, `KPI_SEASON_SHARE`, `CHANNEL_SEASON_SHARE` and `SEASON_CORRELATION` replace `SEASON_OVERLAP`.
- `prepare`, `prepareGeo`, `split`, `splitGeos` and `splitValues` refuse text among the values, and days that are not whole numbers, the dates of `intervals` included, with a `TypeError`. Text was turned into a number or a blank, and a date in text into day 0, unseen.
- A column that the file does not have is a `RangeError` (an `EngineError` with the code `input` before), and after a read that failed there is nothing to read.
- A model with a `period` under 1 is refused with `input`: its season was not checked.
- The fields of `Spec`, `ChannelSpec`, `ControlSpec` and `MediatorSpec` that can be left out are optional in the types, which TypeScript code that reads them back will notice.

New:

- `Engine.readRows` reads rows of JSON in place of a CSV file.
- Every call that takes a column takes its name as well as its position.
- `toReport` gives a run as one JSON object with dates, names, labels and reasons, for charts, storage or other programs. Given what `layered` returned, it has the groups and the labels they lowered.
- In a `Spec`, only `sources` and the `name` of a channel are required.
- `Engine.seasonOverlaps` says before a run which channels will have `seasonal_overlap`.
- `LayeredGroup` has the `flags` of its group, and `preview` of `readCsv` may be `Infinity`, for every row.

## 0.1.0

The first release.

- One Bayesian marketing mix model after Google's Meridian, for a national series, for one series per region (a geo-level hierarchy) and for a full funnel (advertising to counts in between to the KPI).
- A NUTS sampler, a port of nuts-rs, and its diagnostics.
- Contributions, ROI, response curves, budget reallocation, forecasts, results over any periods, comparison of models, the next move and the evaluation of an event (the last two for national models).
- Reliability labels with their reasons on every channel.
- Data preparation from CSV: encodings, dates, long files, regions, column roles.
- The npm package, for browsers and Node 22 or later, without UI or dependencies.
