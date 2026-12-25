# Changes

The MoonBit module `t-ujiie-g/mbtmmm_engine` and the npm package `mbt-mmm` share a version. Until 1.0, a change that breaks code, or that gives other draws for the same data, settings and seed, raises the minor version.

## Unreleased

- `Engine.readRows` reads rows of JSON in place of a CSV file. Every call that takes a column takes its name as well as its position; what is no column is a `RangeError`, and after a read that failed there is nothing to read.
- `toReport` gives a run as one JSON object with dates, names, labels and reasons, for charts, storage or other programs. Given what `layered` returned, it has the groups and the labels they lowered; `LayeredGroup` has the `flags` of its group.
- In `Spec`, what is not used can be left out: only `sources`, and the `name` of a channel, are required. TypeScript code that reads these fields back from a `ChannelSpec`, `ControlSpec`, `MediatorSpec` or `Spec` sees them as optional.
- `prepare`, `prepareGeo`, `split`, `splitGeos` and `splitValues` refuse text among the values, and days that are not whole numbers, with a `TypeError`. Text was turned into a number or a blank, and a date in text into day 0, unseen. The dates of `intervals` are held to the same.
- `preview` of `readCsv` may be `Infinity`, for every row.
- A model with a `period` under 1 is refused with `input`: its season was not checked.
- `seasonal_overlap` reads the season of a channel in another way, so labels change for the same draws: it is now raised by the correlation of the channel in one year with the KPI in the others, or by its calendar share from 0.6 on (0.4 before). Channels whose spend follows the season with much noise were `high` with an overstated ROI.
- `Engine.seasonOverlaps` says before a run which channels will have the flag. In `LIMITS`, `kpiSeasonShare`, `channelSeasonShare` and `seasonCorrelation` replace `seasonOverlap`; in the MoonBit module, `KPI_SEASON_SHARE`, `CHANNEL_SEASON_SHARE` and `SEASON_CORRELATION` replace `SEASON_OVERLAP`.

## 0.1.0

The first release.

- One Bayesian marketing mix model after Google's Meridian, for a national series, for one series per region (a geo-level hierarchy) and for a full funnel (advertising to counts in between to the KPI).
- A NUTS sampler, a port of nuts-rs, and its diagnostics.
- Contributions, ROI, response curves, budget reallocation, forecasts, results over any periods, comparison of models, the next move and the evaluation of an event (the last two for national models).
- Reliability labels with their reasons on every channel.
- Data preparation from CSV: encodings, dates, long files, regions, column roles.
- The npm package, for browsers and Node 22 or later, without UI or dependencies.
