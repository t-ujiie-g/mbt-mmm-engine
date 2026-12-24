# Changes

The MoonBit module `t-ujiie-g/mbtmmm_engine` and the npm package `mbt-mmm` share a version. Until 1.0, a change that breaks code, or that gives other draws for the same data, settings and seed, raises the minor version.

## 0.1.0 (not yet released)

The first release.

- One Bayesian marketing mix model after Google's Meridian, for a national series, for one series per region (a geo-level hierarchy) and for a full funnel (advertising to counts in between to the KPI).
- A NUTS sampler, a port of nuts-rs, and its diagnostics.
- Contributions, ROI, response curves, budget reallocation, forecasts, results over any periods, comparison of models, the next move and the evaluation of an event (the last two for national models).
- Reliability labels with their reasons on every channel.
- Data preparation from CSV: encodings, dates, long files, regions, column roles.
- The npm package, for browsers and Node 22 or later, without UI or dependencies.
