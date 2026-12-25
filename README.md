# mbt-mmm-engine

[![npm](https://img.shields.io/npm/v/mbt-mmm)](https://www.npmjs.com/package/mbt-mmm)
[![mooncakes](https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Fmooncakes.io%2Fapi%2Fv0%2Fmodules%2Ft-ujiie-g%2Fmbtmmm_engine&query=%24.version&prefix=v&label=mooncakes&color=8a2be2)](https://mooncakes.io/docs/t-ujiie-g/mbtmmm_engine)
[![license](https://img.shields.io/npm/l/mbt-mmm)](https://github.com/t-ujiie-g/mbt-mmm-engine/blob/main/LICENSE)
[![types](https://img.shields.io/npm/types/mbt-mmm)](https://www.npmjs.com/package/mbt-mmm)
[![node](https://img.shields.io/node/v/mbt-mmm)](https://nodejs.org/)

Marketing mix modelling (MMM) that runs entirely on the user's machine, in the browser or in Node: an advertiser measures what its advertising did for sales without the sales data leaving its machine.

- **`t-ujiie-g/mbtmmm_engine`**, a [MoonBit](https://www.moonbitlang.com/) module: one Bayesian model after Google's Meridian (national, one series per region, or a full funnel), a NUTS sampler, diagnostics, the numbers derived from the posterior and their reliability labels. It is on this page.
- **`mbt-mmm`**, the npm package built on it: from CSV files or JSON rows to results in web workers, without UI. **For an application in JavaScript or TypeScript, start from [its README](https://github.com/t-ujiie-g/mbt-mmm-engine/blob/main/npm/README.md).**

## Using the MoonBit module

```sh
moon add t-ujiie-g/mbtmmm_engine
```

| Package | What it holds |
| --- | --- |
| `table` | CSV text to numbers and dates, and the sources of a project to the table of a model |
| `model` | the model: its data, parameters, log density and gradient, priors, the quick estimate |
| `sampler` | NUTS, one `Chain` at a time |
| `diagnostics` | R-hat and the effective sample size |
| `post` | contributions, ROI, response curves, reallocation, forecasts and the rest of the results |
| `reliability` | the flags and the label of each channel |
| `num`, `transform` | the numerical building blocks and the media transforms they share |

They are pure MoonBit and are tested on wasm, wasm-gc, js and native.

The ROI of one channel, with its interval and its label:

```moonbit
import {
  "t-ujiie-g/mbtmmm_engine/model",
  "t-ujiie-g/mbtmmm_engine/post",
  "t-ujiie-g/mbtmmm_engine/reliability",
  "t-ujiie-g/mbtmmm_engine/sampler",
}

pkgtype(kind: "executable")
```

```moonbit
fn main {
  measure() catch {
    error => println("cannot be modelled: \{error}")
  }
}

fn measure() -> Unit raise {
  // Two years of weekly sales, and the spend of one channel that runs three weeks in eight.
  let (weeks, per_year) = (104, 52.18)
  let spend = FixedArray::makei(weeks, t => {
    if t % 8 < 3 {
      40.0 + (t * 7 % 20).to_double()
    } else {
      0.0
    }
  })
  let sales = FixedArray::makei(weeks, t => {
    1000.0 + 2.0 * spend[t] + (t * 13 % 40).to_double()
  })
  let config = @model.default_config(weeks, per_year)
  let base = @model.base_design(weeks, config, [])
  let coef_sd = @model.coef_sd(config, base.length())
  let data = @model.build_model_data(
    sales,
    [spend],
    base,
    config.max_lag,
    coef_sd~,
  )
  let model = @model.National(data)

  // Four chains from the quick estimate: the same seed gives the same draws.
  let start = model.quick_estimate().theta
  let mut divergent = 0
  let chains = []
  for k in 0..<4 {
    let chain = @sampler.Chain::new(model, start, 42, k)
    for _ in 0..<@sampler.Settings::default().warmup {
      chain.transition()
    }
    let draws = []
    for _ in 0..<500 {
      chain.transition()
      if chain.stats().diverging {
        divergent += 1
      }
      let theta = FixedArray::make(model.n_params(), 0.0)
      chain.write_position(theta)
      draws.push(theta)
    }
    chains.push(draws)
  }

  // The ROI, and how far it can be trusted.
  let draws = chains.flatten()
  let results = @post.results(draws, model, [])
  let { roi, share, .. } = results.channels[0]
  let inputs = @reliability.data_flags([spend], base.length(), sales, per_year)
  let effect = chains.map(draws => {
    FixedArray::makei(draws.length(), d => draws[d][0])
  })
  let flags = [
    ..inputs.channels[0].flags,
    ..@reliability.posterior_flags(effect, data.spec, 0).flags,
    ..@reliability.effect_flags(share.q50),
    ..@reliability.baseline_flags(results.baseline_share.q50),
    ..@reliability.run_flags(divergent, draws.length()),
  ]
  let label = @reliability.label(inputs.channels[0].data_level, flags)
  println("ROI \{roi.q50} (\{roi.q05} to \{roi.q95}), label \{label.name()}")
  for flag in flags {
    println("- \{flag.name()}")
  }
}
```

It prints an ROI of 2.02 (1.92 to 2.13) with the label `high`; the sales were made with 2. The engine answers however little data there is, so **show the label next to the number**: it says how far to trust it.

Until 1.0, a change that breaks code raises the minor version ([changes](https://github.com/t-ujiie-g/mbt-mmm-engine/blob/main/CHANGELOG.md)).

## The repository

| | |
| --- | --- |
| [docs/](https://github.com/t-ujiie-g/mbt-mmm-engine/blob/main/docs/README.md) | Guides to the npm package, and its API |
| [docs/dev/MODEL.md](https://github.com/t-ujiie-g/mbt-mmm-engine/blob/main/docs/dev/MODEL.md) | The model, the sampler, the reliability labels, the differences from Meridian |
| [docs/dev/FORMATS.md](https://github.com/t-ujiie-g/mbt-mmm-engine/blob/main/docs/dev/FORMATS.md) | Input files, the engine's exports and worker messages |
| [docs/dev/ARCHITECTURE.md](https://github.com/t-ujiie-g/mbt-mmm-engine/blob/main/docs/dev/ARCHITECTURE.md) | Layers and packages |
| [docs/dev/COMMANDS.md](https://github.com/t-ujiie-g/mbt-mmm-engine/blob/main/docs/dev/COMMANDS.md) | Every command and golden |
| [docs/dev/VISION.md](https://github.com/t-ujiie-g/mbt-mmm-engine/blob/main/docs/dev/VISION.md) | Goals, principles, scope and the plan (Japanese) |
| [PROGRESS.md](https://github.com/t-ujiie-g/mbt-mmm-engine/blob/main/PROGRESS.md) | Where things stand (Japanese) |
| [AGENTS.md](https://github.com/t-ujiie-g/mbt-mmm-engine/blob/main/AGENTS.md) | How to work in this repository |

`scripts/setup.sh` installs the toolchain on Linux x86_64 only; elsewhere install the version pinned in `scripts/toolchain.env` first.

The model has a Python reference (NumPy, in `bench/reference/`), checked against PyMC, and the golden data the engine is tested against (`bench/golden/`).

```sh
scripts/setup.sh --python                       # the pinned toolchain, npm dependencies, Chromium, the reference's .venv
moon test --target all
node --test engine_worker/js/*.test.mjs
(cd bench/reference && ../../.venv/bin/python -m unittest)
(cd npm && npm run build && npm test)
```

The engine and the package are under the Apache License 2.0 ([LICENSE](https://github.com/t-ujiie-g/mbt-mmm-engine/blob/main/LICENSE)); third-party notices are in [NOTICE](https://github.com/t-ujiie-g/mbt-mmm-engine/blob/main/NOTICE).
