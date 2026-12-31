# mbt-mmm

[![npm](https://img.shields.io/npm/v/mbt-mmm)](https://www.npmjs.com/package/mbt-mmm)
[![mooncakes](https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Fmooncakes.io%2Fapi%2Fv0%2Fmodules%2Ft-ujiie-g%2Fmbtmmm_engine&query=%24.version&prefix=v&label=mooncakes&color=8a2be2)](https://mooncakes.io/docs/t-ujiie-g/mbtmmm_engine)
[![license](https://img.shields.io/npm/l/mbt-mmm)](https://github.com/t-ujiie-g/mbt-mmm-engine/blob/main/LICENSE)
[![types](https://img.shields.io/npm/types/mbt-mmm)](https://www.npmjs.com/package/mbt-mmm)
[![node](https://img.shields.io/node/v/mbt-mmm)](https://nodejs.org/)

Marketing mix modelling (MMM) on the user's own machine, in the browser or in Node: what advertising did for sales, from CSV files or JSON rows, without the data being sent anywhere.

- One Bayesian model after Google's [Meridian](https://github.com/google/meridian): adstock, saturation, seasonality, reach and frequency, ROI priors. National, or one series per region (a geo-level hierarchy), or a full funnel (advertising to a count in between, such as branded searches or visits, to sales).
- A NUTS sampler in WebAssembly, one worker per chain. The page's thread computes nothing.
- The results come with 90% intervals, and each channel with a **reliability label** (`high`, `medium`, `low`) and its reasons.
- On a run: response curves, budget reallocation, forecasts, results by month, the next experiment to try, the evaluation of an event.
- No UI, no dependencies, no network request but for the package's own files, nothing stored.

```sh
npm install mbt-mmm
```

## From a table to the ROI of each channel

A table with a date column and one column per series, by day, week or month: a CSV file, or rows of JSON such as `{ date: "2026-01-05", kpi: 1200, search: 300 }`. Each numeric column becomes a source with a role.

```ts
import { Engine, modelOf, type ChannelSpec, type Role, type SampleOptions, type Source } from "mbt-mmm";

type Data = Uint8Array | object[]; // the bytes of a CSV file, or rows of JSON

const read = (engine: Engine, data: Data) => (data instanceof Uint8Array ? engine.readCsv(data) : engine.readRows(data));

async function sourcesOf(engine: Engine, data: Data, roles: Record<string, Role>): Promise<Source[]> {
  await read(engine, data);
  const { days, granularity } = await engine.readDates("date");
  if (granularity === null) throw new Error("the date column has cells that are not dates");
  const sources: Source[] = [];
  for (const [name, role] of Object.entries(roles)) {
    const { values, badCount } = await engine.readNumbers(name);
    if (badCount > 0) throw new Error(`"${name}" has ${badCount} cells that are not numbers`);
    sources.push({ name, role, granularity, days, values });
  }
  return sources;
}

const channel = (name: string): ChannelSpec => ({ name, spend: [name] });

export async function measure(data: Data, sampler: SampleOptions, onProgress = (share: number) => {}) {
  const engine = await Engine.start();
  try {
    const table = await engine.prepare({
      sources: await sourcesOf(engine, data, { kpi: "kpi", search: "spend", social: "spend", video: "spend", promo: "control" }),
      channels: ["search", "social", "video"].map(channel),
      controls: [{ source: "promo" }],
    });
    const sampling = engine.sample(modelOf(table), sampler);
    for await (const { done, total } of sampling) onProgress(Math.min(...done) / total);
    const { results } = await sampling.result;
    return results.channels.map(({ name, roi, reliability }) => ({
      name,
      roi: roi.q50,
      interval: [roi.q05, roi.q95],
      label: reliability.label,
      flags: reliability.flags,
    }));
  } finally {
    engine.close();
  }
}
```

In a page, `await measure(new Uint8Array(await file.arrayBuffer()), { seed: 1 })` for a file and `await measure(rows, { seed: 1 })` for rows. In Node, 22 or later, the same function runs in worker threads; the process ends once `engine.close()` has stopped them (Node runs the TypeScript file as it is from 22.18):

```js
import { readFile } from "node:fs/promises";
import { measure } from "./measure.ts";

console.log(await measure(await readFile("weekly.csv"), { seed: 1 }));
```

The defaults are 4 chains of 1,000 warm-up transitions and 2,000 draws. The same data, settings, seed and version give the same draws. `sampling.cancel()` or an `AbortSignal` stops a run, and `engine.quickResults(model)` answers at once, without intervals or labels.

**Show the label next to the number.** The engine answers however little data there is, and says in the label how far to trust the answer.

## One series per region

Tables with a region column give a model with an effect per region, summed to the country in the results; `geoResults` gives them by region. A table without one (a national campaign) can stand beside them.

```ts
export async function measureRegions(sales: Data, television: Data, people: Data, sampler: SampleOptions) {
  const engine = await Engine.start();
  try {
    const regional = await sourcesOf(engine, sales, { kpi: "kpi", search: "spend", social: "spend" });
    const geos = await engine.readGeos("geo"); // of the table read last
    const national = await sourcesOf(engine, television, { tv: "spend" });
    await read(engine, people);
    const { names, index } = await engine.readGeos("geo");
    const { values } = await engine.readNumbers("population");
    const { table } = await engine.prepareGeo({
      sources: [...regional.map((source) => ({ ...source, geos })), ...national],
      channels: ["search", "social", "tv"].map(channel),
      population: { geos: index.map((i) => names[i]), values },
    });
    const { results } = await engine.sample(modelOf(table), sampler).result;
    return results.channels.map(({ name, roi, reliability }) => ({ name, roi: roi.q50, label: reliability.label }));
  } finally {
    engine.close();
  }
}
```

## A full funnel

A mediator is a count that advertising moves on its way to sales. Each channel's effect is then its total, split into the direct part and the part through each mediator, each with a label.

```ts
export async function measureFunnel(data: Data, sampler: SampleOptions) {
  const engine = await Engine.start();
  try {
    const table = await engine.prepare({
      sources: await sourcesOf(engine, data, { kpi: "kpi", tv: "spend", social: "spend", searches: "mediator" }),
      channels: ["tv", "social"].map(channel),
      mediators: [{ source: "searches", movedBy: ["tv"] }],
    });
    const { results } = await engine.sample(modelOf(table), sampler).result;
    return results.channels.map(({ name, contribution, parts, reliability }) => ({
      name,
      total: contribution.q50,
      label: reliability.label,
      direct: parts!.direct.contribution.q50,
      directLabel: parts!.direct.label,
      // Null for a channel that does not move the mediator.
      throughSearches: parts!.mediators[0]?.contribution.q50 ?? null,
      throughSearchesLabel: parts!.mediators[0]?.label ?? null,
    }));
  } finally {
    engine.close();
  }
}
```

## The rest of the API

The declarations document the calls and their fields, and an editor shows them.

| On a model and its run | |
| --- | --- |
| `reallocate` | the split of a budget that gives the most sales |
| `forecast` | sales over the coming periods of a plan |
| `spans`, `periodCurves`, `periodTotals`, `periodTrial` | results, curves, totals and trials over any periods |
| `geoResults` | what each region brought, for a model of regions |
| `fit`, `holdout`, `holdoutFit` | how well the model fits and predicts |
| `nextMoves` | how much a planned change of spend would narrow each interval |
| `evaluateEvent` | what a campaign or an event brought, on daily data (national models) |
| `mediaModel`, `groupModel`, `layered` | answers by group of channels and by channel |

Before a run: `split` and `splitGeos` for long files (one row per campaign), `defaultPriors` and `roiPriorFromRange` for priors, `recurringPeaks` and `controlCorrelations` for what to check in the data. `toReport` gives a whole run as one JSON object, for a screen, a file or another program, and `toCsv` writes a table that a spreadsheet can open safely.

A file, table or model that cannot be used rejects with an `EngineError`, whose `code` and `detail` say why, and a file that is not text in its encoding with an `EncodingError`. An argument out of range is a `RangeError` or a `TypeError`; `sample` throws it at once. What `cancel()`, a signal or `close()` ends rejects with a `CancelledError`, and a worker that could not run with a `WorkerError`.

## Bundlers and browsers

- The package loads `worker.js` and `engine.wasm` from beside itself. Vite 8 needs no configuration. For the dev server of Vite 7, set `optimizeDeps: { exclude: ["mbt-mmm"] }`. Elsewhere, serve the two files (`mbt-mmm/worker.js`, `mbt-mmm/engine.wasm`) and pass their addresses to `Engine.start({ workerUrl, wasmUrl })`.
- WebAssembly GC is required: Chrome and Edge 119, Firefox 120, Safari 18.2, Node 22, or later.
- Under a content security policy: `script-src 'wasm-unsafe-eval'` and `worker-src 'self'`. With the engine given as bytes (`Engine.start({ wasm })`) the package works under `connect-src 'none'`.
- The declarations name types of the browser: TypeScript needs `"DOM"` in `lib`, in a Node project too.

## Documentation

- [Preparing the data](https://github.com/t-ujiie-g/mbt-mmm-engine/blob/main/docs/data.md): roles, channels, regions, and what a refusal means.
- [Models and priors](https://github.com/t-ujiie-g/mbt-mmm-engine/blob/main/docs/model.md): settings, priors, a run, comparing models, groups of channels.
- [Results and reliability labels](https://github.com/t-ujiie-g/mbt-mmm-engine/blob/main/docs/results.md): every flag and what to do about it.
- [Planning](https://github.com/t-ujiie-g/mbt-mmm-engine/blob/main/docs/planning.md): budgets, forecasts, the next experiment, the evaluation of an event.
- [API](https://github.com/t-ujiie-g/mbt-mmm-engine/blob/main/docs/api.md): every function, class and constant.

How it works inside:

- [The model](https://github.com/t-ujiie-g/mbt-mmm-engine/blob/main/docs/dev/MODEL.md): its formulas, priors, labels and how it differs from Meridian.
- [The formats](https://github.com/t-ujiie-g/mbt-mmm-engine/blob/main/docs/dev/FORMATS.md): files, roles, how a table is prepared and why one is refused.
- [Changes](https://github.com/t-ujiie-g/mbt-mmm-engine/blob/main/CHANGELOG.md).

Until 1.0, a change that breaks code raises the minor version.

Licensed under the Apache License 2.0; ported code keeps its licenses (NOTICE).
