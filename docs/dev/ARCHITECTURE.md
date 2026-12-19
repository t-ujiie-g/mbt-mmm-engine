# Architecture

How the repository is meant to be put together. `AGENTS.md` §4 has the short map and the invariants; goals and principles are in [VISION.md](VISION.md), the model in [MODEL.md](MODEL.md), layouts and messages in [FORMATS.md](FORMATS.md).

The React application that reads this package lives in another, private repository; so does on-device storage once it has left `npm/` (PROGRESS.md).

Today `bench/`, the documents and every package below exist: `num` (`sum`, `dot`, the elementary functions, `norm_ppf`, `norm_cdf`, `log_gamma`, `log_beta`, the random number generator `Rng`, the comparison the golden tests use), `transform`, `model`, `diagnostics`, `sampler`, `table`, `post`, `reliability`, `testdata`, `wasmio` and `engine_worker`. Each phase replaces the planned description of what it builds with the description of what is there (AGENTS.md §7); a package below that turns out wrong is changed here first, with the user's confirmation when it moves a boundary (VISION §7).

## Three layers

```
an application (in another repository: the screens, text, charts)
  ↑ imports
npm/      TypeScript package `mbt-mmm`: projects, storage, workers, result files. No UI.
  ↑ loads
engine    MoonBit, compiled to wasm-gc, one module run in workers. No DOM, no storage, no network.
```

The engine knows numbers and nothing about files or screens. The package knows files, storage and workers and nothing about how results are drawn. An application draws. A second front end (a Web Component, a different framework, a command line for tests) must be possible on the package alone.

## MoonBit packages

Module `t-ujiie-g/mbtmmm_engine` at the repository root, one directory per package. The table is the plan. There now: `num`, `transform`, `model`, `sampler`, `diagnostics`, `table` (`read_csv`, `read_number`, `read_date`, the calendar, typed columns, `split_sum`, `detect_granularity`, `prepare`), `post`, `reliability`, `testdata` for the tests, and the wasm-gc entry `wasmio` and `engine_worker`.

| Package | Holds | Reference |
| --- | --- | --- |
| `num` | the elementary functions, defined once so that every package computes them with the same code, and `sigmoid`; `norm_ppf`, `norm_cdf`, `log_beta`, `trigamma`; `sum`, `mean` and `dot` over `FixedArray[Double]`, `median`, `clamp`; `within` for the tests' tolerances; the random number generator | |
| `transform` | scaling, `knot_design`, `fourier_design`, `weekday_design` (the day-of-week columns of a model of days), `adstock` and its derivative, `hill`, `frequency_hill`, `log_frequency` | `transform_reference.py` |
| `model` | the description of a channel (`Channel`: its `Variable`, its `Effect`, its `Priors`) and `paid_total_prior`; the priors as the screens ask them: an ROI prior from a range or from an experiment's estimate (`roi_prior_from_range`, `roi_prior_from_estimate`), what a prior says (`roi_prior_above`) and the priors' order on the wire (`Priors::to_array`, `from_array`, `PRIORS_PER_CHANNEL`); the inputs no model can be built from (`DataError`, `ChannelError`); the model's data (`media` and `base` as one series per channel and per column, the frequency of the reach-and-frequency channels, the prior parameters per channel and what the log density needs computed from them once), built for spend alone (`build_model_data`) or from a description (`build_channel_model_data`); the priors' constants, `constrain` / `unconstrain`, `logp_and_grad` with its preallocated `Workspace`, `default_config`, the quick estimate | `model_reference.py`, `pymc_model.py` |
| `sampler` | `Chain`: one chain of NUTS on the model's `logp_and_grad`, with the adaptation of the step size and of the scale of each parameter; a transition allocates nothing (every tree of the recursion owns its states and a merge exchanges them); `Settings`, `Stats` | `sampler_reference.py`, itself a port of nuts-rs |
| `diagnostics` | `rhat`, `ess_bulk` | `diagnostics_reference.py`, ArviZ |
| `post` | at one parameter vector: `decompose`, `channel_total`, `response_curve`, `marginal_roi`; over the draws: `summarize` (mean and NumPy's quantiles) and `results` (baseline and contributions in each period; per channel its total, ROI, share, marginal ROI and response curve); `reallocate` (the best spend for a budget, in equal steps, and what it gives); `future_base_design` and `forecast` (the KPI over a plan's periods: baseline, contributions with the carryover, expected and predicted KPI); `next_move` (how much each channel's interval would narrow if a plan's periods were observed, MODEL.md "Next move"); `spans` (the results over spans of the data: what falls in each, what its activity brought, its ROI, MODEL.md "Results over a span"); `period_curves` (each channel's response curve over a set of periods and its next unit's return, MODEL.md "Response curves over periods") and `period_trial` (new amounts tried per channel, the changes and their total added draw by draw); `event_pace`, `check_windows` and `event_effect` (the evaluation of an event: the multiplier and the uplift of its days against the predicted KPI, MODEL.md "Evaluation of an event"); the comparison of models: `fitted`, `fit_metrics` (R², MAPE, wMAPE) and `holdout_length`; `pooled_roi`, the ROI of several channels together (MODEL.md "Layers") | `post_reference.py` |
| `reliability` | the thresholds of MODEL.md "Reliability labels" as constants; `Flag` and `Level` with their names; `data_flags` (on each channel's variable), `posterior_flags` (on each channel's effect draws, with `diagnostics` and the quantiles of `post`), `run_flags` (divergent transitions), `label`; the layers (MODEL.md "Layers"): `trade_offs` (`TradeOff`, `TRADE_OFF_CORRELATION`, the flag `TradesOff`) and `lowest`; the label of a next move: `NextMoveFlag`, `next_move_flags`, `next_move_label`, `NEXT_MOVE_ESS_SHARE`; `recurring_peaks` (MODEL.md "Recurring peaks of the KPI"); the label of an evaluated event: `EventFlag`, `event_label` and its constants (`EVENT_CHECK_BAND`, `EVENT_CHECKS_LOW`, `EVENT_CHECK_WIDTH`) and `EVENT_USUAL_CHANGE`; the controls that are the KPI again: `control_correlations`, `kpi_like_controls`, `control_flags`, `KPI_LIKE_CORRELATION` (the flag `KpiLikeControl`) | `reliability_reference.py` |
| `table` | CSV text to cells, cells to numbers and dates, `split`, putting sources on days, the table of days, weeks or months with what it reports and refuses | `table_reference.py` (text) and `prepare_reference.py` (sources to a table); mbt-map's `formats` and `tableops` as examples of the shape |
| `testdata` | for tests only: the goldens as `<name>_golden` strings and the synthetic datasets as `<dataset>_fixture` strings, `Dataset` with `parse`, `channels`, `model`, `fixture_model` and `head`, `fixture_config`, `channel_of`, `weeks_per_year`, `all_within`. Imported `for "test"` only, so it links `@json` into no entry | `synthetic.py`, `make_fixtures.py` |
| `wasmio` | linear-memory input and output of the wasm-gc entry: f64s, bytes, and `Reader` / `Writer` of the packed layout (FORMATS.md "Engine exports") | mbt-map's `wasmio` |
| `engine_worker` | the wasm-gc entry: the exports the worker glue calls (FORMATS.md "Engine exports"): reading a CSV file, its columns and splits, the prepared table, the recurring peaks of its KPI, the calendar shares and the correlations of the controls with the KPI, the dataset and its model, the quick estimate, one chain, the summary of the pooled chains with their reliability, the layers of a grouping, the reallocation, the forecast, the next move, the results over spans, the response curves over periods and the amounts tried, the evaluation of an event (its effect, its check windows and its label) and the comparison of models; `js/host.mjs` writes its input and reads its output, packed or not | mbt-map's `worker` |

Dependency direction, never reversed: `num ← transform ← model ← sampler`; `model ← post ← reliability`; `num ← diagnostics ← reliability`; `num ← table`; `model ← testdata` and `table ← testdata`, which only tests import; `wasmio ← engine_worker` only, and `engine_worker` imports the rest.

The pure packages run and are tested on every backend. Only `wasmio` and the export surface of `engine_worker` are wasm-gc specific.

mbt-map's `tableops` computes with style expressions and imports `geom` and `style`, so it is not a dependency here: `table` is a small package of its own.

## npm package

`npm/` is the package `mbt-mmm`, private for now (VISION §5): no UI, ESM with its types. `npm run build` writes `dist/`: `index.js` (the API), `worker.js` (the worker, bundled with the engine glue) and `engine.wasm`.

- `src/index.ts`: the exports and `Engine`: `start`, `close`; files and tables `readCsv`, `readNumbers`, `readDates`, `split`, `splitValues`, `dropCsv`, `prepare`; before a run `quick`, `quickResults`, `defaultPriors`, `priorSteps`, `roiPriorFromRange`, `roiPriorFromEstimate`, `roiPriorReading`, `paidTotalPrior`, `recurringPeaks`, `calendarShares`, `controlCorrelations`, `defaultReallocation`; `sample`; on a run `reallocate`, `forecast`, `nextMoves`, `spans`, `periodCurves`, `periodTrial`, `fit`, `holdout`, `holdoutFit` and `resultFile`; on a model of days `evaluateEvent`.
- `src/model.ts`: `modelOf` (a prepared table to a model with the defaults), `monthSpans` (the months of a table as spans), `sliceModel` (a model cut to periods), and models, plans and draws as messages take them. `src/days.ts`: day numbers as dates, months and days of the week.
- `src/event.ts`: the evaluation of an event (MODEL.md "Evaluation of an event"): the fits of the event and of its check windows through the engine's workers, and `movedWithEvent`.
- `src/client.ts`: one worker and its calls; `EngineError`, `CancelledError`.
- `src/worker.ts`: the worker's message loop ("Worker messages").
- `src/store.ts`: `Store`, projects and runs in OPFS ("On-device storage"): writes go to a worker, reads happen on the page. `src/container.ts`: the project file. `src/templates.ts`: templates kept across projects.
- `src/validate.ts`: JSON and the checks of what is read back. `src/settings.ts`: the sampler's defaults, the sampler of an event's check windows (`EVENT_CHECK_SAMPLER`), the most chains (`MAX_CHAINS`) and the most multipliers of a curve over periods (`MAX_MULTIPLIERS`). `src/limits.ts`: a copy of the engine's limits (`mmm_limits`) for messages. `src/version.ts`: the engine version runs record.
- `src/names.ts`: the names the engine gives by position (levels, flags, roles, granularities, the fields of the priors), typed from the glue; `test/package.test.ts` checks each against the glue, the engine's codes and the unions of `src/types.ts`.
- `src/decode.ts`: encodings, run in the worker.
- `src/types.ts`: what the API takes and gives.
- `src/layers.ts`: an analysis in layers (MODEL.md "Layers"): the models of the media and of their groups from one model and a grouping, and the layers read from their two runs (all advertising, each medium's label held to its group's, trade-offs). A run's own layers (`mmm_layers`) come with its results.
- `src/result.ts`: result files at the `index` and `amounts` levels, read back as untrusted (FORMATS "Result file"), and tables for a spreadsheet.

The worker is bundled with the engine glue, which belongs to the engine (`engine_worker/js/`, "MoonBit packages"): `host.mjs` (input and output, packed or not) and `engine.mjs` (each export's layout, read and written in one place), typed for TypeScript by `engine.d.mts`.

Every call returns a Promise; a run is also an async iterator of its progress, and can be cancelled. Nothing computes on the page's thread. JSON is written and read in TypeScript, not in the wasm.

## bench

`bench/reference/` is the Python reference and its tests, `bench/fixtures/synthetic/` the datasets it generates, `bench/golden/` the expected values the MoonBit tests read, through a generated copy in the package that reads them ([COMMANDS.md](COMMANDS.md) has each golden, its pass condition and how it reaches the tests). The scripts are grouped by what they are for: `bench/checks/` (what CI runs), `bench/timing/` (timings, which drive `bench/entry`, a wasm-gc package of exports for measuring) and `bench/decisions/` (the measurements behind a decision), sharing `bench/lib/`; they write `bench/results/*.json` (COMMANDS.md "Measurements"). The engine's glue tests (`engine_worker/js/*.test.mjs`) import `bench/lib/harness.mjs` to build the bench entry and read the datasets, so the engine depends on `bench/lib` for its tests.

Real client data never enters the repository; a local `bench/fixtures/private/` is gitignored for runs on the developer's own machine.
