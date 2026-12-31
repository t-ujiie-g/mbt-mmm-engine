# Commands

The full command list. `AGENTS.md` §1 has the few every session needs. What a test checks in detail is in the test; this file has the commands, the goldens and their pass conditions, and the measurements.

## MoonBit

From the repository root:

```sh
moon check --target all          # every backend; --deny-warn after a refactor
moon test --target all           # one package: moon test <pkg-dir> --target all [-F "glob"]
moon fmt
moon info                        # commit .mbti diffs with the code
node --test engine_worker/js/*.test.mjs   # the wasm-gc entry in Node
```

The entry tests build the wasm-gc release and call its exports through the glue of `engine_worker/js`. They check it against `bench/entry`, which calls the MoonBit API directly (bit for bit), against the goldens (within the bounds of their MoonBit tests), and that every error code is returned where it should be.

## npm

```sh
(cd npm && npm ci && npm run build)        # dist/: index.js, worker.js, the same for Node, engine.wasm, the declarations
(cd npm && npm run typecheck && npm test)  # types; unit tests in Node (test/*.test.ts)
(cd bench && npm ci) && node bench/checks/chromium.mjs   # the package in a browser
node bench/checks/size.mjs                 # the size of what a page loads, as npm/dist was last built
node bench/checks/consumer.mjs             # the package as a user installs it, in Node and in Vite
(cd npm && npm audit) && (cd bench && npm audit)
```

`chromium.mjs` runs `weekly_3ch.csv`, a daily event trial, the three files of `geo_small` and a file with two mediators (the inputs of `funnel_weekly`) through the package's API in a page, from the files' bytes to the results. The results must equal, bit for bit, the same steps through the engine's exports in Node; the page is served under a content security policy, and the only requests are GETs of its own files. It runs in Chromium unless `BROWSER` is `firefox` or `webkit`.

`size.mjs` adds up `engine.wasm`, `index.js` and `worker.js` of `npm/dist`, gzip at level 9: at most 160,000 bytes (VISION §2).

`consumer.mjs` packs the package (`npm pack`), installs it in an empty project outside the repository and runs the examples of `npm/README.md` there as they stand, from the bytes of synthetic files to the results: under the type checker with the module resolution of a bundler and of Node, in Node, and in Chromium from the dev server and from the build of Vite 8. The results must be the same text everywhere, and the Node process must end by itself once the engine is closed. The examples of the guides (`docs/data.md`, `model.md`, `results.md`, `planning.md`) are typed there too, one file each, and every function of them runs in Node on the synthetic files. Vite 7 needs `optimizeDeps: { exclude: ["mbt-mmm"] }` for its dev server, which otherwise moves the package's code away from its worker and wasm (tried by hand, 2026-12-24).

## Publishing

```sh
node bench/checks/mooncake.mjs             # the MoonBit module as a user has it
node bench/checks/consumer.mjs             # the npm package as a user has it
moon publish --dry-run                     # needs `moon login`
(cd npm && npm publish --dry-run)          # builds first (`prepack`)
```

`mooncake.mjs` packages the module (`moon package`), checks that it holds the eight packages that compute and nothing of the repository's own (`.moonignore`), and runs the example of `README.md` from an empty project on every backend; the ROI must be within 0.1 of the 2 its data were made with, under the label `high`.

The module and the npm package share one version: `moon.mod`, `npm/package.json` and `npm/src/version.ts` (tests compare them), with an entry in `CHANGELOG.md`. The owner of the accounts publishes; a version once published cannot be replaced.

1. In a pull request: the version in the three files and its section `## X.Y.Z` in `CHANGELOG.md`, which becomes the text of the GitHub release. `node bench/checks/release.mjs vX.Y.Z` checks both.
2. mooncakes, by hand from an up-to-date `main` with the pinned toolchain: `moon publish`. It has no OIDC, and its token has no place in CI.
3. npm, by the tag: `git tag vX.Y.Z && git push origin vX.Y.Z`. `release.yml` runs the checks and `posterior.mjs`, stages the version with `npm stage publish` and creates the GitHub release (about 8 minutes). A `v*` tag cannot be moved or deleted (a ruleset of the repository). The version is public once it is approved with 2FA, on npmjs.com under Staged Packages or with `npm stage approve <stage-id>`.

The trusted publisher of `mbt-mmm` on npmjs.com is GitHub Actions, owner `t-ujiie-g`, repository `mbt-mmm-engine`, workflow `release.yml`, no environment, `npm stage publish` only; 0.2.0 was the first version staged through it. One made anew expires unless it publishes within 2 days. Without a publisher that matches, staging fails with E401: set it, then `gh run rerun <run-id> --failed`, which goes on from the failed job under the same tag.

## The Python reference

`bench/reference/` was written and run with Python 3.13. NumPy is enough for the reference and its tests; PyMC, ArviZ and SciPy are needed only to compare with them and to regenerate the `posterior*.json`.

```sh
scripts/setup.sh --python                       # .venv with the pinned versions of requirements.txt
cd bench/reference
python3 -m unittest -v                          # about 490 tests, about 4 minutes; some are skipped without PyMC, ArviZ, SciPy
python3 make_fixtures.py                        # every dataset and every golden except the PyMC draws
python3 make_fixtures.py --posterior            # also samples with PyMC: about 5 minutes on 2 cores
```

With one or more of these options, `make_fixtures.py` writes only what they name, and the embedded copies. An unknown option is refused before anything is written.

| Option | Writes |
| --- | --- |
| `--channels` | the datasets and goldens of the channels beyond spend; with `--posterior`, their PyMC posterior |
| `--geo` | the geo datasets, `geo.json`, `quick_geo.json`, `geo_results.json`, and the timed `geo_47`; with `--posterior`, `posterior_geo.json` |
| `--funnel` | the datasets of a full funnel, `funnel.json`, `funnel_results.json` and `funnel_labels.json` |
| `--history` | `history.json` |
| `--recorded` | `recorded.json` and `funnel_gaps.csv`; with `--posterior`, `posterior_recorded.json` |
| `--season`, `--daily`, `--group`, `--spans`, `--period-curves`, `--period-totals`, `--reallocation-periods`, `--next-move`, `--controls` | the golden of that name |
| `--event` | `event.json` and the daily trial `event_base_large_0.json` |
| `--text`, `--prepare`, `--prepare-geo` | `text.json`, `prepare.json`, `prepare_geo.json` |
| `--timed` | the timing-only dataset `weekly_10ch_mixed` and its description |

The modules:

- `<package>_reference.py` for `num`, `transform`, `model`, `sampler`, `diagnostics`, `post`, `reliability`: the reference of the engine package of the same name (MODEL.md). `table_reference.py` (text into cells, numbers and dates), `prepare_reference.py` (sources into a table) and `prepare_geo_reference.py` (the same with a geo column) are that of `table` (FORMATS.md).
- `geo_reference.py` and `geo_post_reference.py` (MODEL.md "Geography"), `funnel_reference.py` (MODEL.md "Full funnel").
- `pymc_model.py`: the same model stated in PyMC, independent of the hand-written density and gradient.
- `next_move.py`: the ways of predicting the narrowing of an interval that `next_move_methods.py` compares.
- `synthetic.py`, `synthetic_geo.py`, `synthetic_funnel.py`: the datasets, from seeded generators with known parameters. `trials.py`: the trials of `bench/decisions/`. `dataset_files.py` writes and reads their files; `dataset_models.py` makes their models.
- `make_fixtures.py` writes the datasets and the goldens, which `goldens_<subject>.py` compute. `text_cases.py`, `prepare_cases.py` and `prepare_geo_cases.py` hold the invented inputs of `text.json`, `prepare.json` and `prepare_geo.json`.
- `test_<module>.py`: the tests of a module. `test_goldens.py` checks that the committed fixtures, goldens and embedded copies are what the reference computes; `reference_testing.py` holds what the tests share.

Change the model in this order: MODEL.md, the reference and its tests, `make_fixtures.py`, then the MoonBit code. A golden is never edited by hand.

## Goldens

A golden compares the engine with the reference. All are under `bench/golden/`, read by the MoonBit tests of the package named. Each has a pass condition, and loosening one is a design change (AGENTS.md §2).

- **How a golden reaches a test.** Core MoonBit reads no files, so `make_fixtures.py` also writes each golden and dataset the tests read as a `pub let` string in `testdata` (`<name>_golden.mbt`, `<dataset>_fixture.mbt`). The reference tests fail while a copy differs from its file.
- **Tolerances** are relative to the expected value, absolute where it is 0 (`@num.within`). They allow for the last bits of `exp`, `log`, `sin` and `cos` differing between NumPy and the engine, which the mode of a quick estimate and a trace of the sampler amplify, and nothing more.
- **Where they were made.** Most on Linux x86_64 with the versions of `requirements.txt`; `quick.json` and the three goldens of the channels beyond spend on the dev machine (macOS arm64). Another NumPy or platform moves last bits, by at most 1e-13 relative where measured: inside every pass condition, and no reason to commit a golden again.
- **Draws.** Where a golden needs draws, it holds parameter vectors near the start of the quick estimate that stand in for them.

| File | Package | What it holds | Pass condition |
| --- | --- | --- | --- |
| `transforms.json` | `transform` | adstock and its derivative, `hill`, the knot and Fourier columns, the scales of `weekly_3ch` | within 1e-12 |
| `logp_grad.json` | `model` | 8 parameter vectors per dataset with the log density and gradient | value within 1e-10, gradient within 1e-8 |
| `season_prior.json` | `model` | the same under a seasonal prior that shrinks with order, and the prior width of each baseline column | widths within 1e-15; value within 1e-10, gradient within 1e-8 |
| `group_prior.json` | `model` | the same with every channel of `weekly_mixed` in one group | the group's channels identical; value within 1e-10, gradient within 1e-8 |
| `channels.json` | `model`, `post` | for `weekly_mixed` and `weekly_count`: how the model reads the dataset, 8 parameter vectors with the log density, gradient and constrained parameters, and the baseline, contributions and curves at the first | description and constrained parameters within 1e-12; value within 1e-10, gradient within 1e-8; baseline, contributions and curves within 1e-10 |
| `daily.json` | `transform`, `model`, `post` | weekday columns; 120 days of an event trial as a model with no channels and with one: baseline columns, prior widths, log density and gradient, a forecast of 10 days | weekday columns and widths identical; baseline columns within 1e-14, future ones within 1e-12; value within 1e-10, gradient within 1e-8; summaries within 1e-10 |
| `quick.json`, `quick_channels.json` | `model` | the quick estimate: its start, the log density and number of evaluations after each of the first 20 iterations, the mode | start within 1e-15; along the path evaluations identical and log density within 1e-9; at the mode the log density within 1e-6 and every parameter within 1e-3, both absolute |
| `geo.json` | `model` | `channels.json` for `geo_small` and `geo_skewed`, with each geo's baseline and contributions | as `channels.json` |
| `quick_geo.json` | `model` | `quick.json` for the two geo models | start and path as `quick.json`; at the mode the log density within 1e-5 and every parameter within 1e-2, both absolute |
| `history.json` | `model`, `post`, `reliability` | four datasets with media before the KPI, a control of the geos per capita: the description, log density and gradient, quick estimate, results, and the geos' flags | as `logp_grad.json` or `geo.json`, `quick.json` or `quick_geo.json`, and `geo_results.json` |
| `funnel.json` | `model`, `post` | the outcome model and each mediator's of `funnel_weekly` and `funnel_geo`: the sizes, the start of the quick estimate, the log density, gradient and each `ec`, the contributions, curves and marginal ROI | start and `ec` within 1e-12; value within 1e-10, gradient within 1e-8; results within 1e-10 |
| `decompose.json` | `post` | the baseline, contributions and response curves at one parameter vector of `weekly_3ch` | within 1e-10 |
| `results.json` | `post` | what `results` makes of 37 vectors of `weekly_3ch`, `weekly_mixed` and `weekly_count` | within 1e-10; NaN exactly where the golden has null |
| `reallocation.json` | `post` | `reallocate` with its defaults and three other budgets and bounds | steps identical; budget and spend within 1e-12; summaries within 1e-10, the uplift relative to the total before |
| `forecast.json` | `post` | the median each channel is scaled by; `forecast` over 13 weeks with the controls at their mean, and planned with a noise seed | medians within 1e-15; controls assumed identical; baseline columns within 1e-12; summaries within 1e-10 |
| `spans.json` | `post` | `spans` over a quarter, a burst of 4 weeks, the last 56 weeks and the whole data | KPI and spend within 1e-12; summaries within 1e-10 |
| `period_curves.json` | `post` | `period_curves` over four sets of periods and `period_trial` over two | channels identical; spend and the end of the spend seen within 1e-12; summaries within 1e-10 |
| `period_totals.json` | `post` | `period_totals` over three sets of periods, of two national datasets, one of geos and a full funnel | channels identical; spend and the end of the spend seen within 1e-12; summaries within 1e-10 |
| `reallocation_periods.json` | `post` | `reallocate_periods` over three sets of periods, with other budgets and bounds, of the models of `period_totals.json` | steps identical; budget, spend and the end of the spend seen within 1e-12; summaries within 1e-10, the uplift relative to the total before |
| `fit.json` | `post` | the fitted KPI and its metrics; the holdout's length, expected KPI and metrics | holdout length and periods left out of MAPE identical; fitted series and metrics within 1e-10 |
| `geo_results.json` | `post`, `reliability` | for the two geo models, every result above for the country, the results per geo over spans with the most each label can be, the next move of two plans per geo, the correlation of each control with the KPI, and the flags and points per effect of each channel | steps, channels, controls assumed and lengths identical; KPI, spend, the end of the spend seen, budgets and baseline columns within 1e-12; summaries, fitted series and metrics within 1e-10; correlations within 1e-12; flags and levels identical, points per effect and the ratios of the next move within 1e-9 |
| `funnel_results.json` | `post` | every result above of the total effect of a full funnel, those per geo for its geo models, with and without media before the KPI, and the next move | steps of the reallocation identical; KPI, spend and budget within 1e-12; the rest within 1e-10, the next move within 1e-9 |
| `funnel_labels.json` | `reliability` | `total_flags` and the label of a total effect on 144 combinations of direct part, paths and size | flags and labels identical |
| `event.json` | `post`, `reliability` | `event_pace`, `event_effect` with a noise seed, `check_windows` on five cases, `event_label` at and around its bounds | pace within 1e-12; summaries within 1e-10; check windows, labels and flags identical |
| `next_move.json` | `post`, `reliability` | `next_move` on 200 vectors, 8 weeks, seed 20261212 and 30 replications, with every channel kept and with one paused; the cases of its flags and label | ratios and effective draws within 1e-9; draws, flags and labels identical |
| `layers.json` | `post`, `reliability` | the pooled ROI of sets of channels; the trade-offs of draws under several groupings | partners and flags identical; pooled ROI within 1e-10, correlations within 1e-12 |
| `reliability.json` | `reliability` | the data flags of five datasets; the posterior flags of effect draws stored in the file; the labels under 0, 1 and 1% divergent transitions | flags, counts, partners and labels identical; `interval_ratio`, `contraction`, `variation`, `max_correlation` and `rhat` within 1e-9, `ess_bulk` within 1e-8 |
| `controls.json` | `reliability` | controls that are the KPI again: `control_correlations`, `kpi_like_controls`, `control_flags` | correlations within 1e-12; KPI-like controls and flags identical |
| `peaks.json` | `reliability` | `recurring_peaks` and its running median on four trials and on made series | runs identical; running medians within 1e-12 |
| `diagnostics.json` | `num`, `diagnostics` | `norm_ppf` at 8 points; `rhat` and `ess_bulk` of four small sets of chains | `norm_ppf` within 1e-13, `rhat` within 1e-10, `ess_bulk` within 1e-8 |
| `random.json` | `num` | for 5 seeds and 4 chains each: raw outputs, uniform and normal numbers | outputs and uniform numbers identical; normal numbers within 1e-14, absolute |
| `sampler.json` | `sampler` | three chains of the reference sampler, 50 warm-up transitions and 10 after, transition by transition | below |
| `recorded.json` | `model`, `post`, `reliability`, `engine_worker` | `weekly_3ch` and `weekly_mixed` with gaps in the record of the KPI: the log density and gradient, quick estimate, results, spans, fit, holdout and data checks; `funnel_weekly` whose sales alone have the gaps; `geo_small` with gaps of every geo: the models with one `sigma` and one per geo, and what `geo_results.json` holds | as the goldens of the same numbers without gaps |
| `posterior.json`, `posterior_channels.json`, `posterior_geo.json`, `posterior_recorded.json` | `sampler`, by `node bench/checks/posterior.mjs` | PyMC's posterior of the datasets: statistics per parameter, and the true parameters | below |
| `text.json` | `table` | cells read as numbers and dates, CSV texts, typed columns, cells written for a spreadsheet, the limits | everything identical, numbers by their bits |
| `prepare.json` | `table` | the tables `prepare` makes of sources, with mediators too, and the refusals it gives, splits, granularities | periods, names, flags, reported days and refusals identical; values within 1e-12 |
| `prepare_geo.json` | `table` | the same of `prepare_geo`, with lists of geos | as `prepare.json`; geos (those a source lacks too) and populations identical |

**The quick estimate.** The first 20 iterations are compared closely, so that a change to the method fails the test. The mode is compared loosely, because the path amplifies the last bits of every step. A geo model's mode has wider bounds because the hierarchy has flat directions: from starts moved by 1e-13, the reference itself ends up to 3.5e-3 apart in a parameter and 7.5e-6 in the log density.

**`sampler.json`.** A chain amplifies the last bits about tenfold every five transitions, so it cannot be compared to its end. Over the first 25 transitions of every trace, and over all 60 of the `weekly_3ch` trace (with its final scale), the integers and flags are identical and every number is within 1e-8, relative to the larger of 1 and the expected value. The reference's own check recomputes the first 20 transitions within 1e-6.

**The posteriors of PyMC.** Another sampler never reproduces the draws, so they are compared statistically. For every parameter of every dataset (for the channels beyond spend and the geos, every coordinate of `unconstrained`), with the engine's default settings and the seed 20261205:

- the mean within 0.2 posterior standard deviations of PyMC's,
- the standard deviation within 15%,
- the 5% and 95% quantiles within 0.3 standard deviations,
- `rhat` below 1.01 and `ess_bulk` above 400.

`node bench/checks/posterior.mjs` checks them on the wasm-gc build and exits with 1 when a bound does not hold. It takes about five minutes, so CI does not run it on a pull request: run it before one that changes `num`, `transform`, `model`, `sampler` or a posterior golden, and say so in its description. `geo_skewed` takes longer and is checked on its own (`--datasets geo_skewed --out posterior_geo_skewed`). It is not a `moon test`: the backends differ in the last bit of the elementary functions, so each runs another realisation of the chains.

### Datasets

`bench/fixtures/synthetic/`, columns `date, kpi, <channels>, <controls>`, from seeded generators with known parameters.

| Dataset | Rows | Channels | Made to show |
| --- | --- | --- | --- |
| `weekly_3ch` | 156 weeks | search (always on), social (on and off), video (4 bursts); a promotion flag | a well-specified case: 19 parameters |
| `weekly_low` | 52 weeks | display and social moving together, search almost constant, video for 5 weeks, affiliate | what each data flag catches |
| `weekly_short` | first 26 weeks of `weekly_low` | the same | too little data: the engine still answers, every label low |
| `daily_2ch` | 400 days from a Wednesday | search, social | daily to weekly: partial weeks at both ends |
| `weekly_mixed` | 156 weeks | search (spend), display (impressions), video (reach and frequency), posts (no spend, a share); a promotion flag | one channel of each kind, a KPI in currency: 23 parameters |
| `weekly_count` | 156 weeks | as `weekly_3ch` | a KPI that is a count without a value per unit: 18 parameters |
| `weekly_10ch` | 156 weeks | 10 channels of spend; a promotion flag | the size of the time target of VISION §2: 40 parameters; only timed |
| `event_base_large_0` | 758 days | none: the KPI, the spend of all ads and an event of 14 days | the evaluation of an event with a known multiplier; a JSON file |
| `weekly_10ch_mixed` | 156 weeks | 10 channels of every kind; a promotion flag | the same size with every kind: 42 parameters; only timed |
| `geo_small` | 5 geos x 104 weeks | search and social per geo, tv national; a temperature per geo, a national holiday flag | a geo model with a national channel: 53 parameters |
| `geo_skewed` | 10 geos x 104 weeks, the largest geo 36% | as `geo_small`, and video (reach and frequency per geo) | a population as skewed as Japan's broadcast areas: 98 parameters |
| `geo_47` | 47 geos x 104 weeks | as `geo_skewed` | a population like Japan's prefectures: 357 parameters; only timed |
| `funnel_weekly` | 156 weeks | tv, video (reach and frequency), social, brand search ads; the mediators brand searches and site visits | a full funnel with a known direct effect, effect through each mediator and part no advertising brings |
| `funnel_gaps` | 156 weeks | those of `funnel_weekly`, with the searches as the only mediator | a full funnel with weeks without a record of the sales |
| `funnel_geo` | 5 geos x 104 weeks | the same, the visits national | the same for a geo model, with a national mediator |

- A channel whose variable is its spend has one column with its name. Otherwise it has `<channel>_spend` and `<channel>_<variable>`; a channel without spend has its variable alone.
- A geo dataset is three files, as FORMATS.md "Geography" reads them: `<name>.csv` (a row per date and geo), `<name>_national.csv` and `<name>_population.csv`. Populations are invented.
- `funnel_weekly` and `funnel_geo` have no files: `funnel.json` holds their inputs.
- A dataset that is only timed is in no golden, so a JSON file beside it (`weekly_10ch_mixed.json`, `geo_47.json`) describes its channels.

### Against Meridian

`bench/checks/against_meridian.py` runs Meridian 2.2.2 itself beside the reference, on synthetic datasets whose baseline both can state (knots at whole periods, no seasonality), with Meridian's own default priors. At 40 random parameter vectors a dataset it compares the log density, the fit, the contributions per period, the ROI, the marginal ROI of a 1% increase and the response curves. It passes when every difference is below 1e-9 of the largest value, and writes `bench/results/meridian.json`.

```sh
python3 -m venv .venv-meridian                  # about 3 GB; gitignored
.venv-meridian/bin/pip install -r bench/checks/meridian-requirements.txt
.venv-meridian/bin/python bench/checks/against_meridian.py   # about a minute
```

Not in CI: run it when the formulas of the reference change, or to follow a newer Meridian.

## Measurements

Every script runs from the repository root, with Node 22 and, for Python, the pinned `.venv`. A script that writes a result writes `bench/results/<name>.json`, its date and engine commit first (a commit this history does not have is of the private repository the engine was written in before it moved here); the committed results are what PROGRESS.md and MODEL.md quote, and a cloud session does not rewrite them (CLOUD.md §3).

| Folder | Holds |
| --- | --- |
| `bench/checks/` | checks of whole runs: `posterior.mjs` ("Goldens"), `against_meridian.py` ("Against Meridian"), `chromium.mjs`, `size.mjs`, `consumer.mjs` ("npm"), `mooncake.mjs`, `release.mjs` ("Publishing") |
| `bench/timing/` | timings, run alone on the dev machine (AGENTS.md §5) |
| `bench/decisions/` | the measurements behind a decision (a default, a rule of the labels, a method). They record no time, so they may run in parallel threads and in a cloud session |
| `bench/lib/` | what the scripts share, one subject a file |
| `bench/entry/` | the wasm-gc package of exports the timings drive; not part of the engine |

`bench/lib/harness.mjs` is also what the entry tests import, so they check a change to it.

### Timings

`--browsers` also runs a script in every browser that opens the page it serves on 127.0.0.1:8377. A result carries a fingerprint of the bits computed, so that two runs can be told to have done the same work.

| `node bench/timing/…` | Times | Result |
| --- | --- | --- |
| `elementary.mjs [--browsers]` | `logp_and_grad` with MoonBit's `@math` and with the host's `Math` | `elementary.json` |
| `quick.mjs [--browsers]` | one quick estimate per dataset | `quick.json` |
| `logp_geo_scale.mjs [--geos 1,10,47] [--browsers]` | `logp_and_grad` on a national dataset repeated `G` times | `logp_geo_scale.json` |
| `table.mjs [--browsers]` (`node --expose-gc`) | reading a CSV at the sizes of its limits, and the heap it takes | `table.json` |
| `sampler.mjs` | the sampler under 10 settings and 8 seeds, about 30 minutes; `--large`, `--channels` and `--browsers` run the 10-channel datasets, the channels beyond spend, and three settings in browsers | `sampler.json`, `sampler_large.json`, `sampler_channels.json`, `sampler_browsers.json` |
| `sampler_geo.mjs [--datasets a,b] [--browsers]` | the sampler on the geo datasets under the defaults; `ms_slowest` estimates a run with a worker per chain. `--warmup W --draws D` tries the script and writes nothing | `sampler_geo.json` |
| `geo_after_run.mjs [--check]` | the results per geo and the next move of a geo model, at 10 and 47 geos, about 4 minutes; `--check` runs each once and writes nothing | `geo_after_run.json` |
| `stages.mjs` | the stages of the reallocation and of the summary's diagnostics | `stages.json` |
| `plan.mjs` (`node --expose-gc`) | what follows a run at the size of the time target: the summary, reallocation, forecast and fit | `plan.json` |
| `npm.mjs` | the npm package in Chromium, a worker per chain: the national model at the size of the time target and the 10 geos of `geo_skewed`, from the files to the plans; and the size of what it ships. About 5 minutes. `--warmup W --draws D` tries the script and writes nothing | `npm_timing.json` |

### Decisions

The JavaScript ones build `npm/` first and run the trials of `trials.py` through the exports the workers call, one trial at a time per thread. Unless said otherwise a trial runs with the default priors, baseline and sampler, seed 1. `--seeds N` and `--first-seed F` choose the trials. An answer is *missed* when the truth is outside its 90% interval, *wrong* when missed or more than 50% off, *right* when inside and within 25%.

| `node bench/decisions/…` | Question | Decides (MODEL.md) | Result |
| --- | --- | --- | --- |
| `labels.mjs` | how often the labels are wrong; seeds 5 to 9 check rules chosen on 0 to 4 | "Reliability labels" | `labels.json`, `labels-seeds-5-9.json`, `labels-seeds-10-14.json` |
| `season_overlap.mjs` | the rule of `seasonal_overlap`, on the runs `labels.mjs` and `geo_labels.mjs` kept; the rules were fixed before weekly seeds 10 to 14 and geo seeds 6 to 8 (`geo_labels_season.json`) were run | "Reliability labels" | `season_overlap.json` |
| `layers.mjs` | the ROI of a group summed within a run, or from a run of its own | "Layers" | `layers.json` |
| `layer_labels.mjs` | the labels of the layers as decided | "Layers" | `layer_labels.json` |
| `data_volume.mjs` | how the seasonal columns count in the data-volume rule | "Reliability labels" | `data_volume.json` |
| `group_prior.mjs` | whether correlating the log ROIs of a group helps; several hours | "Priors" | `group_prior.json` |
| `season_prior.mjs` | whether a seasonal prior that shrinks with order helps; several hours | "Priors" | `season_prior.json` |
| `season_options.mjs` | whether an ROI moves with how the season is modelled | "Defaults" | `season_options.json` |
| `peak_periods.mjs` | what entering the recurring peaks as a period does | "Recurring peaks of the KPI" | `peak_periods.json` |
| `span_labels.mjs` | the label of an ROI over a span | "Results over a span" | `span_labels.json` |
| `curves.mjs [--thin K] [--runs FILE]` | how often the curves over a set of periods miss the truth; `--runs` takes up the runs of a stopped invocation | "Response curves over periods" | `curves.json` |
| `kpi_like.mjs [--event-seeds M] [--limit L]` | the rule for a control that is the KPI again | "Reliability labels" | `kpi_like.json` |
| `event.mjs [--trials N] [--baseline B]` | the baseline of an event: the days before it, or the engine's model, with one setting changed by `--baseline` | "Evaluation of an event" | `event.json`, `event_<B>.json` |
| `event_labels.mjs [--trials N \| --relabel]` | the label of an event; `--relabel` applies the rules to the runs kept | "Reliability labels" | `event_labels.json` |
| `event_noise.mjs [--trials N \| --relabel]` | the same when the days jump | "Reliability labels" | `event_noise.json` |
| `event_own_period.mjs [--trials N]` | how the event's own declared period stands in the plan | "Evaluation of an event" | `event_own_period.json` |
| `comoving.mjs` | a control that jumps with the KPI during an event | "Evaluation of an event" | `comoving.json` |
| `geo_labels.mjs --seeds N [--first-seed F] [--default-sampler] [--every K] [--noise shared\|own] [--eta-sd X --out DIR] [--name NAME]` | the runs behind the labels of a geo model; trials kept are not run again, and those of another engine commit or sampler are refused. `--name` names the result, as `geo_labels_confirm` and `geo_labels_season` for seeds no rule was chosen on | "Reliability labels of a geo model" | `geo_labels*.json` |
| `geo_gaps.mjs [--seeds N] [--first-seed F]` | the labels of a geo and of a national model on the geo trials, with periods without a record of the KPI | "Periods without a record" | `geo_gaps.json`, `geo_gaps-seeds-A-B.json` (from another first seed) |
| `geo_labels_report.mjs [--confirm]` | the candidate rules on those runs, of engines up to 0.1.0 (the rule of `seasonal_overlap` changed after); `--confirm` on seeds no rule was chosen on | "Reliability labels of a geo model" | `geo_labels_rules.json`, `geo_labels_confirm_rules.json` |
| `geo_effects.mjs [--first-seed F] [--seeds N]` | the ROI of each geo beside the truth on the geo trials, with what a rule may read of it | "Results per geo" | `geo_effects-seeds-A-B.json` |
| `geo_effects_report.mjs` | the candidate rules of the labels per geo on those runs, seeds 0 and 1 and then 2 and 3 | "Results per geo" | `geo_effects.json` |
| `geo_convergence.mjs --cache DIR [--settings a,b] [--seeds S,…] [--report]` | which coordinates of `geo_47` do not converge, and what helps; `--report` writes the result from the runs kept in DIR | "Reliability labels of a geo model" | `geo_convergence.json` |

| `.venv/bin/python bench/decisions/…` | Question | Decides (MODEL.md) | Result |
| --- | --- | --- | --- |
| `geo_holdout.py [--seeds N]` | what the holdout of a geo model is given | "Results of a geo model" | `geo_holdout.json` |
| `geo_sampler.py [--warmup N] [--draws N] [--datasets a,b]` | the reference sampler on the geo datasets | "Geography" | `geo_sampler.json` |
| `sampler_options.py` | the choices the port of the sampler leaves open; about 40 minutes | "Sampler" | `sampler_options.json` |
| `next_move_methods.py [--seeds N]` | the way of predicting how much an interval narrows; about 3 hours. Runs the engine through `next_move_fit.mjs` | "Next move" | `next_move.json` |
| `funnel.py --cache DIR [--seeds N] [--first-seed F] [--kinds K ...]` | a full funnel under four priors of a mediator, on the trials of `funnel_trials.py`, run in the engine through `funnel_fit.mjs` | "Priors of a full funnel", "Reliability labels of a full funnel" | the runs, in DIR |
| `funnel_report.py --cache DIR [--name NAME]` | those priors and the rules for the label of the total, on the runs in DIR | the same | `funnel.json` |
| `funnel_next_move.py --cache DIR --share-b B [--seeds N] [--report]` | the next move of a full funnel against refits; `--report` writes the result from the plans in DIR | "Next move of a full funnel" | `funnel_next_move.json` |
| `geo_next_move.py --cache DIR [--first-seed F] [--seeds N] [--report NAME]` | the next move of a geo model, a plan per geo, by three ways against refits: 63 plans a seed, about an hour on 4 cores; `--report` writes the result from the plans in DIR. Runs the engine through `geo_next_move_fit.mjs` | "Next move of a geo model" | `geo_next_move_0.json`, `geo_next_move_1.json` |
| `prior_options.py` | the default priors of a count KPI and of a channel without spend; about 50 minutes, needs PyMC | "Priors" | `prior_options.json` |
| `prior_sizes.py` | the same at other sizes; about 100 minutes, needs PyMC | "Priors" | `prior_sizes.json` |
| `prior_presets.py` | the steps of the priors of `alpha` and `ec`; about 70 minutes, needs PyMC | "Priors as they are asked" | `prior_presets.json` |

The three `prior_*.py` take `smoke` to try a few short fits and write nothing. `trial_data.py` prints the trials as JSON for the JavaScript scripts.

## Reference sources

Code to port from is cloned into `.repos/` (gitignored) at a pinned tag or commit and read there; record the pin and the notice in `NOTICE` when the port lands. Never run anything from `.repos/` (AGENTS.md §8.1); "Against Meridian" runs the release from PyPI instead.

## CI

GitHub Actions, one workflow per concern in `.github/workflows/`, each but the last two started by a pull request that changes what it reads (its `paths`). A newer push stops the run of the one before.

| Workflow | Runs | When |
| --- | --- | --- |
| `moon.yml` | `moon check`, the tests on wasm-gc and js, the entry in Node, `moon fmt --check`, `.mbti` up to date, `mooncake.mjs` | MoonBit code, the glue, goldens, datasets, `bench/lib/`, `scripts/`, `README.md`, `.moonignore`, `mooncake.mjs` |
| `npm.yml` | `npm audit`, types, unit tests, `chromium.mjs`, `size.mjs`, `consumer.mjs` | `npm/` with its README, the guides (`docs/*.md`), the engine without its tests, the three checks, goldens, datasets |
| `reference.yml` | the reference tests with NumPy only, installed by its hash | `bench/reference/`, goldens, datasets, `testdata/` |
| `posterior.yml` | `posterior.mjs` | by `release.yml`, or by hand (Actions, "Run workflow") |
| `release.yml` | `release.mjs`, the checks of `moon.yml` and `npm.yml` on the packages, `posterior.yml`; then npm and the GitHub release ("Publishing") | a tag `v*` |

A pull request of `docs/dev/`, PROGRESS.md or `bench/results/` alone starts nothing; the two READMEs and the guides in `docs/` hold examples that are run. A test that reads a new file adds it to the `paths` of its workflow.
