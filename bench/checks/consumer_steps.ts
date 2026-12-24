// What an application writes with mbt-mmm, from the bytes of weekly_3ch.csv to the results: the same
// file in Node, in Vite and under the type checker (consumer.mjs).
import { Engine, modelOf, type Progress, type SampleOptions, type Spec } from "mbt-mmm";

export async function steps(bytes: Uint8Array, options: SampleOptions) {
  const engine = await Engine.start();
  try {
    const file = await engine.readCsv(bytes);
    const { days, granularity } = await engine.readDates(0);
    const sources: Spec["sources"] = [];
    for (const [i, role] of (["kpi", "spend", "spend", "spend", "control"] as const).entries()) {
      const { values } = await engine.readNumbers(i + 1);
      sources.push({ name: file.header[i + 1], role, granularity: granularity!, days, values });
    }
    const spec: Spec = {
      sources,
      channels: file.header.slice(2, 5).map((name) => ({ name, spend: [name], media: [], reach: null, frequency: null, kind: "other", outcome: false })),
      controls: [{ source: file.header[5], mean: false, search_volume: false }],
      intervals: [],
      kpi_outcome: false,
    };
    const model = modelOf(await engine.prepare(spec));
    const sampling = engine.sample(model, options);
    const progress: Progress[] = [];
    for await (const p of sampling) progress.push(p);
    const { chains, results } = await sampling.result;
    const last = progress.at(-1)!;
    return { draws: chains.map((c) => Array.from(c.draws)), results, done: [last.done, last.total], fitted: Array.from((await engine.fit(model, { chains })).fitted) };
  } finally {
    engine.close();
  }
}
