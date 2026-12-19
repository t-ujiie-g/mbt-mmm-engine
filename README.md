# mbt-mmm-engine

Marketing mix modelling that runs entirely in the browser: an advertiser measures what its advertising did for sales without the sales data leaving its machine, and hands its agency a result file instead of the data.

This repository holds the engine and the package built on it:

- a [MoonBit](https://www.moonbitlang.com/) engine, module `t-ujiie-g/mbtmmm_engine`, compiled to wasm-gc: one Bayesian model after Google's Meridian, a NUTS sampler, diagnostics, the numbers derived from the posterior and their reliability labels;
- the TypeScript package `mbt-mmm`, without UI: data preparation, sampling in workers, results;
- a Python reference of the model (NumPy) and the golden data the engine is tested against.

It is under development and not yet released. Version 0.1.0 is to add a geo-level hierarchy and a two-stage funnel model (media to an intermediate measure such as branded search, then to the KPI).

| | |
| --- | --- |
| [docs/dev/MODEL.md](docs/dev/MODEL.md) | The model, the sampler, the reliability labels, the differences from Meridian |
| [docs/dev/FORMATS.md](docs/dev/FORMATS.md) | Input files, the result file, the engine's exports and worker messages |
| [docs/dev/ARCHITECTURE.md](docs/dev/ARCHITECTURE.md) | Layers and packages |
| [docs/dev/COMMANDS.md](docs/dev/COMMANDS.md) | Every command and golden |
| [docs/dev/VISION.md](docs/dev/VISION.md) | Goals, principles, scope and the plan (Japanese) |
| [PROGRESS.md](PROGRESS.md) | Where things stand (Japanese) |
| [AGENTS.md](AGENTS.md) | How to work in this repository |

```sh
scripts/setup.sh --python                       # the pinned toolchain, npm dependencies, Chromium, the reference's .venv
moon test --target all
(cd bench/reference && ../../.venv/bin/python -m unittest)
(cd npm && npm run build && npm test)
```

Apache-2.0. See [NOTICE](NOTICE).
