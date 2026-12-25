# NOTICE-dev: reference code, test data and development dependencies

Not distributed. What is listed here is used only in this repository, to state the model and to
compare the engine with other implementations. The third-party code that is distributed is in
[NOTICE](NOTICE).

## Reference implementation (`bench/reference/`)

- `transform_reference.py` and `model_reference.py`, the model: written for this project after the model of Meridian
  (https://github.com/google/meridian, Apache License 2.0, Copyright Google LLC): the adstock
  and Hill transforms, the transform of reach and frequency, the ROI parameterisation, the
  priors of a channel without spend and of a count KPI, and the default priors. The formulas
  and defaults were checked against Meridian's source at commit `03e356b` (version 2.2.2),
  which was read (MODEL.md "Differences from Meridian"), and by running Meridian 2.2.2 on the
  same data (`bench/checks/against_meridian.py`). No code of Meridian is copied.
- `geo_reference.py`, the geo model: written for this project after Meridian's geo hierarchy
  (same repository, license and commit): the scaling per capita, the log-normal hierarchy of
  the media effects with non-centred deviations, the intercepts per geo with a baseline geo, the
  hierarchy of the control coefficients and the defaults of their priors (MODEL.md "Geography").
  No code of Meridian is copied. The geo datasets of `bench/fixtures/synthetic/` (`geo_small`,
  `geo_skewed`, `geo_47`) are drawn by `synthetic_geo.py` from seeded generators; their populations are invented.
- `diagnostics_reference.py`, `rhat` and `ess_bulk`: the algorithms of Vehtari, Gelman, Simpson,
  Carpenter and Buerkner, "Rank-normalization, folding, and localization: An improved R-hat for
  assessing convergence of MCMC" (Bayesian Analysis, 2021), written to compute as ArviZ
  (https://github.com/arviz-devs/arviz, Apache License 2.0) and Stan
  (https://github.com/stan-dev/stan, BSD 3-Clause License) do, and compared with ArviZ.
- `num_reference.py`, `norm_ppf`: P. J. Acklam's rational approximation of the inverse normal
  cumulative distribution function. The FAQ of the author's page (http://home.online.no/~pjacklam/notes/invnorm/,
  no longer online) answers "What about copyright?" with "You can use the algorithm for whatever purpose you
  want, but please show common courtesy and give credit where credit is due." That answer is read as quoted
  in the header of https://github.com/liorzoue/js-normal-inverse (2026-12-19); the page itself could not be
  fetched. The credit is given in `NOTICE` and in `num/norm_ppf.mbt`.

## Tools the goldens are made and checked with

Installed from PyPI (`bench/reference/requirements.txt`), not vendored: NumPy (BSD 3-Clause),
SciPy (BSD 3-Clause), PyMC (Apache License 2.0), PyTensor (BSD 3-Clause), ArviZ (Apache License 2.0).
`bench/golden/posterior.json`, `bench/golden/posterior_channels.json`, `bench/golden/posterior_geo.json` and the draws in
`bench/golden/reliability.json` are output of PyMC's NUTS sampler on the synthetic datasets.

In an environment of its own (`bench/checks/meridian-requirements.txt`), also not vendored: Meridian
(Apache License 2.0) with JAX, TensorFlow and TensorFlow Probability (Apache License 2.0).

## Ported code in the reference

- `bench/reference/sampler_reference.py`: a port of nuts-rs 0.19.0
  (https://github.com/pymc-devs/nuts-rs, commit f9a4e84), Copyright (c) 2022 Adrian Seyboldt
  and the PyMC developers, MIT License, reduced to NUTS with a diagonal mass matrix.

## Test data

- `bench/fixtures/synthetic/`: the CSV datasets, `weekly_10ch_mixed.json` (the description of
  that dataset's channels) and `event_base_large_0.json` (a daily event trial), written by
  `bench/reference/make_fixtures.py` with `synthetic*.py` and `trials.py` from seeded random numbers. No external
  or real data.

## Development dependencies

Installed from npm with exact versions and a committed lockfile, not vendored and not
distributed: the package `mbt-mmm` has no run-time dependency.

- `npm/`: esbuild 0.28.2 (MIT License), TypeScript 7.0.2 (Apache License 2.0).
- `bench/`: Playwright 1.63.0 (Apache License 2.0), with the browsers it downloads; Vite 8.4.6
  (MIT License), which `consumer.mjs` bundles the package with.
