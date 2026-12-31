# API

Every name `mbt-mmm` exports. The declarations have the parameters and the fields of each result, and an editor shows them; this page says what there is and where it is explained.

- [`Engine`](#engine)
- [Functions](#functions)
- [Errors](#errors)
- [Constants](#constants)
- [Types](#types)

## `Engine`

`const engine = await Engine.start(options?)`. One worker reads files, prepares tables and computes from a run, and each chain of a run has a worker of its own. Every method returns a promise but `sample` and `close`. An engine can be used for any number of files and runs; the file it reads columns from is the one read last. A `column` is its name or its position.

`Engine.start` takes `workerUrl` and `wasmUrl` when the two files are not served beside the package, or `wasm` with the bytes or the compiled module.

### Files and rows ([Preparing the data](data.md))

| Method | Gives |
| --- | --- |
| `readCsv(bytes, { encoding?, delimiter?, preview? })` | the header, the first rows and what was detected (`CsvFile`) |
| `readRows(rows, { preview? })` | the header and the first rows (`RowsRead`) of rows of JSON, in place of a file |
| `readDates(column)` | the day of each row and the granularity (`DateColumn`) |
| `readNumbers(column)` | the value of each row (`NumberColumn`) |
| `readGeos(column)` | the region of each row (`GeoColumn`) |
| `splitValues(column, values)` | the distinct values of a column of names, with their totals |
| `split(column, days, values, groups?)` | a series per name, for a long file |
| `splitGeos(column, geoColumn, days, values, groups?)` | the same, with regions |
| `dropCsv()` | nothing: forgets the file or the rows |

### Tables ([Preparing the data](data.md))

| Method | Gives |
| --- | --- |
| `prepare(spec)` | the table of a national model (`PreparedTable`) |
| `prepareGeo(spec)` | the table from files with regions, and what to check in them (`GeoPreparation`) |

### Before a run ([Models and priors](model.md))

| Method | Gives |
| --- | --- |
| `controlCorrelations(kpi, controls, recorded?)` | which controls are mostly the KPI again |
| `calendarShares(series, periodsPerYear, recorded?)` | how much of each series repeats every year |
| `seasonOverlaps(kpi, variables, periodsPerYear, recorded?)` | which channels follow the season of the KPI or run in the same weeks every year under it, and will have `seasonal_overlap` |
| `recurringPeaks(kpi, periodsPerYear, recorded?)` | the periods of the year in which the KPI peaks every year |
| `defaultPriors(variable)` | the default priors of a channel |
| `priorSteps()` | the steps offered for the carryover and the saturation |
| `roiPriorFromRange(low, high)` | the ROI prior with that range as its middle 90%, or null |
| `roiPriorFromEstimate(estimate, standardError)` | the ROI prior of an experiment, or null |
| `roiPriorReading(prior, value?)` | the range of an ROI prior and the probability above `value`, or null |
| `paidTotalPrior(kpiTotal, spendTotals)` | the ROI prior for a KPI that is a count without a value, or null |

### A run ([Models and priors](model.md#a-run))

| Method | Gives |
| --- | --- |
| `sample(model, options)` | a `Sampling`: iterate it for the progress, `result` is the `Run`, `cancel()` stops it |
| `quickResults(model)` | contribution, ROI and share of each channel in milliseconds, without interval, label or warning |
| `quick(model)` | the parameters of the quick estimate alone |

### On a run

| Method | Gives | |
| --- | --- | --- |
| `spans(model, run, spans)` | the results of months or any spans | [Results](results.md#by-month-or-any-span) |
| `geoResults(model, run, span?)` | the results of each region, for a model of regions | [Results](results.md#by-region) |
| `fit(model, run)` | the fitted KPI and its errors | [Models](model.md#comparing-models) |
| `holdout(model)` | the model without the last tenth of the periods, or null | [Models](model.md#comparing-models) |
| `holdoutFit(model, holdout, run)` | how well a run of it predicts that tenth | [Models](model.md#comparing-models) |
| `periodCurves(model, run, periods, multipliers)` | the response curve of each channel over a set of periods | [Planning](planning.md#trying-amounts) |
| `periodTotals(model, run, sets, multipliers)` | what the channels bring together over each of several sets of periods | [Planning](planning.md#the-return-of-a-month) |
| `periodTrial(model, run, periods, multipliers)` | what new amounts in those periods change | [Planning](planning.md#trying-amounts) |
| `reallocate(model, run, options?)` | the split of a budget that brings the most | [Planning](planning.md#splitting-a-budget) |
| `defaultReallocation()` | how far it lets a channel move by default, and its steps | |
| `forecast(model, run, plan)` | the KPI over the periods of a plan | [Planning](planning.md#a-forecast) |
| `nextMoves(model, run, plans)` | how much plans would narrow each interval; for a model of regions, plans by region | [Planning](planning.md#the-next-experiment) |
| `evaluateEvent(model, event, options)` | what an event brought; samples by itself, national models of days | [Planning](planning.md#the-evaluation-of-an-event) |

### `close()`

Stops every worker. Calls that wait, and calls made after it, reject with a `CancelledError`. In Node the process ends only once the engine is closed.

## Functions

| Function | |
| --- | --- |
| `modelOf(table, { kpiValue? })` | the model of a prepared table, with every default |
| `monthSpans(table)` | the months of a table as spans |
| `mediaModel(model, grouping)`, `groupModel(model, grouping)` | the two models of an analysis by group |
| `layered(media, groups, grouping)` | the results of the two, read together |
| `nextMoveLabel(label, move)` | the label of what a next move predicts for a channel |
| `movedWithEvent(multiplier, usual)` | whether a control moved with an event, the rule behind `movedControls` |
| `isGeoTable(table)`, `isGeoModel(model)` | whether it is of regions |
| `nationalSeries(series)`, `nationalFrequency(reach, frequency)` | the country's series from those of the regions |
| `samplerSettings(options)` | the settings of a run with the defaults filled in, to record them |
| `decode(bytes, encoding?)`, `detectEncoding(bytes)` | the text of a file, as `readCsv` reads it |
| `toReport({ table, model, run, options, spans?, reallocation?, forecast?, layers?, periods? })` | a run as one JSON object ([Results](results.md#a-json-report)) |
| `toCsv(rows)` | CSV that a spreadsheet opens safely |

## Errors

| Class | When |
| --- | --- |
| `EngineError` | the engine refused an input: `code`, and `detail` for `csv` and `prepare` |
| `EncodingError` | a file is not text in its encoding (`encoding`) |
| `FileTooLargeError` | a file has more than `MAX_FILE_BYTES` (`bytes`) |
| `CancelledError` | a run was cancelled, or the engine closed |
| `WorkerError` | a worker could not be loaded, or failed |
| `GeoModelError` | `evaluateEvent` was given a model of regions, or `nextMoves` one with mediators (`call`) |
| `RangeError`, `TypeError` | an argument is out of range or of the wrong kind; `sample` throws it at once |

| `EngineError.code` | What was refused |
| --- | --- |
| `csv` | [a file](data.md#a-file-code-is-csv) |
| `prepare` | [a table](data.md#a-table-code-is-prepare) |
| `data` | the series of a model: lengths that differ, a number that is not finite, a negative spend |
| `scale` | a KPI that never changes, or a channel that is 0 throughout |
| `channel` | a channel's description or its priors, such as an ROI without spend |
| `knots` | a baseline (`config`) larger than the data |
| `plan` | a budget, bounds or a plan that cannot be used |
| `national_per_capita` | `controlsPerCapita` for a control without a series per region |
| `input` | an input the engine cannot read: another length, or a value out of range |
| `output` | a result too large for the memory |

A model made by `modelOf` meets the codes `data`, `channel` and `input` only once it was changed.

## Constants

| Constant | |
| --- | --- |
| `ENGINE_VERSION` | the version, to record with a result |
| `LIMITS` | the largest inputs and the thresholds of the labels. A release may change a value: read it from here |
| `DEFAULT_SAMPLER` | 4 chains, 1,000 warm-up transitions, 2,000 draws, target acceptance 0.99 |
| `EVENT_CHECK_SAMPLER` | the sampler of the check windows of an event |
| `DEFAULT_MULTIPLIERS` | those of `responseCurve`: 0 to 2, a quarter apart |
| `MAX_CHAINS`, `MAX_TRANSITIONS`, `MAX_MULTIPLIERS`, `MAX_FILE_BYTES` | the most a call takes |
| `ENCODINGS`, `GRANULARITIES`, `VARIABLES`, `EFFECTS`, `FLAGGED_KINDS` | the values of the types `Encoding`, `Granularity`, `Variable`, `Effect` and `FlaggedKind` |

## Types

| For | Types |
| --- | --- |
| Files | `EngineOptions`, `CsvFile`, `RowsRead`, `Column`, `Delimiter`, `BadCells`, `NumberColumn`, `DateColumn`, `GeoColumn`, `Split`, `SplitValues`, `GeoSplit` |
| A table | `Spec`, `GeoSpec`, `Source`, `GeoSource`, `Role`, `ChannelSpec`, `ControlSpec`, `MediatorSpec`, `Interval`, `Population`, `PreparedTable`, `PreparedChannel`, `PreparedMediator`, `PreparedGeoTable`, `PreparedGeoChannel`, `PreparedGeoMediator`, `GeoPreparation`, `InputFlag`, `GeoInputFlag` |
| A model | `Model`, `GeoModel`, `AnyModel`, `ModelChannel`, `ModelMediator`, `GeoModelChannel`, `GeoModelMediator`, `GeoSeries`, `Config`, `Priors`, `RoiPrior`, `RoiPriorReading`, `PriorSteps`, `CarryoverPrior`, `SaturationPrior`, `PeakRun`, `SeasonOverlap`, `Grouping` |
| A run | `SampleOptions`, `SamplerSettings`, `Sampling`, `Progress`, `Run`, `RunDraws`, `Chain`, `MediatorRun`, `QuickResults`, `QuickChannel` |
| Results | `Results`, `ChannelResults`, `Summary`, `Reliability`, `Level`, `Flag`, `Parts`, `PartResults`, `MediatorResults`, `RunLayers`, `TradeOff`, `Layered`, `LayeredGroup`, `LayeredMedium`, `Span`, `SpanResults`, `SpanPart`, `GeoResults`, `GeoChannelResults`, `Fit`, `FitMetrics`, `Holdout` |
| A report | `ReportInput`, `Report`, `Estimate`, `ReportChannel`, `ReportOwn`, `ReportPart` |
| Planning | `PeriodCurve`, `PeriodTotals`, `PeriodTrial`, `ReallocationOptions`, `Reallocation`, `ChannelReallocation`, `Plan`, `Forecast`, `NextMovePlan`, `GeoNextMovePlan`, `NextMove`, `NextMoveFlag`, `DayRange`, `EventOptions`, `EventEvaluation`, `EventSegment`, `EventFlag` |
| Refusals | `EngineErrorCode`, `CsvErrorKind`, `CsvErrorDetail`, `PrepareErrorKind`, `PrepareErrorDetail` |
