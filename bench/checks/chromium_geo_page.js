// The page of chromium_geo.mjs: the three files of geo_small from their bytes to the results of the
// country through the API of mbt-mmm, as an application calls it.
import { Engine, groupModel, isGeoModel, isGeoTable, layered, mediaModel, modelOf, monthSpans, nationalSeries } from "/dist/index.js";

const channel = (name) => ({ name, spend: [name], media: [], reach: null, frequency: null, kind: "other", outcome: false });

// The sources of a file by the role of each column, with the geo of each row when it has the column.
async function sourcesOf(engine, bytes, roles) {
  const file = await engine.readCsv(Uint8Array.from(bytes));
  const { days, granularity } = await engine.readDates(0);
  const geos = file.header.includes("geo") ? await engine.readGeos(file.header.indexOf("geo")) : null;
  const sources = [];
  for (const [name, role] of Object.entries(roles)) {
    const { values } = await engine.readNumbers(file.header.indexOf(name));
    sources.push({ name, role, granularity, days, values, geos });
  }
  return sources;
}

// The geo and the population of each row of the population file.
async function populationOf(engine, bytes) {
  await engine.readCsv(Uint8Array.from(bytes));
  const { names, index } = await engine.readGeos(0);
  return { geos: index.map((i) => names[i]), values: (await engine.readNumbers(1)).values };
}

const refusal = (promise) => promise.then(() => null, ({ name, code, call, detail, message }) => ({ name, code, call, detail, message }));

window.runGeo = async (files, settings) => {
  const engine = await Engine.start();
  const spec = {
    sources: [
      ...(await sourcesOf(engine, files.local, { kpi: "kpi", search: "spend", social: "spend", temperature: "control" })),
      ...(await sourcesOf(engine, files.national, { tv: "spend", holiday: "control" })),
    ],
    channels: ["search", "social", "tv"].map(channel),
    controls: [
      { source: "temperature", mean: true, search_volume: false },
      { source: "holiday", mean: false, search_volume: false },
    ],
    intervals: [],
    kpi_outcome: false,
    population: await populationOf(engine, files.population),
  };
  const { table, ignored_population, absent_geos } = await engine.prepareGeo(spec);
  const model = modelOf(table);
  const quick = await engine.quickResults(model);
  const run = await engine.sample(model, settings).result;
  const T = table.starts.length;
  const H = 4;
  const plan = { horizon: H, controls: [null, new Array(H).fill(0)], media: model.channels.map((c) => nationalSeries(c.media).slice(-H)) };
  const holdout = await engine.holdout(model);
  const holdoutRun = await engine.sample(holdout.model, settings).result;
  const fits = [await engine.fit(model, run), await engine.holdoutFit(model, holdout, holdoutRun)];
  const periods = [10, 11, 12, 60];
  // The layers: search and social as one group, tv as another, which stays national.
  const grouping = { groupOf: [0, 0, 1], names: ["online", "tv"] };
  const media = await engine.sample(mediaModel(model, grouping), settings).result;
  const groups = await engine.sample(groupModel(model, grouping), settings).result;

  // The same files with the geos put in two areas, and summed to the country.
  const areas = await engine.prepareGeo({ ...spec, groups: [["geo_01", "東"], ["geo_02", "東"], ["geo_03", "西"], ["geo_04", "西"], ["geo_05", "西"]] });
  const country = (await engine.prepareGeo({ ...spec, country: true })).table;
  // The national spend of tv beside the rows of social as its impressions, without those of geo_05.
  const social = spec.sources.find((s) => s.name === "social");
  const kept = social.days.map((_, row) => row).filter((row) => social.geos.names[social.geos.index[row]] !== "geo_05");
  const pick = (values) => kept.map((row) => values[row]);
  const impressions = { ...social, name: "impressions", role: "media", days: pick(social.days), values: pick(social.values), geos: { names: social.geos.names, index: pick(social.geos.index) } };
  const allocated = await engine.prepareGeo({ ...spec, sources: [...spec.sources, impressions], channels: [{ ...channel("tv"), media: ["impressions"] }] });
  // The files with the KPI from its eleventh week on: the media of ten weeks comes before it.
  const from = [...new Set(spec.sources[0].days)][10];
  const lateSources = spec.sources.map((s) => {
    if (s.role !== "kpi") return s;
    const rows = s.days.map((_, row) => row).filter((row) => s.days[row] >= from);
    const at = (values) => rows.map((row) => values[row]);
    return { ...s, days: at(s.days), values: at(s.values), geos: { names: s.geos.names, index: at(s.geos.index) } };
  });
  const lateTable = (await engine.prepareGeo({ ...spec, sources: lateSources })).table;
  const lateModel = { ...modelOf(lateTable), controlsPerCapita: [true, false], controlsMean: [false, false] };
  const late = {
    table: lateTable,
    mode: Array.from(await engine.quick(lateModel)),
    runs: await Promise.all(
      [lateModel, (await engine.holdout(lateModel)).model, groupModel(lateModel, grouping)].map(async (m) => (await engine.sample(m, settings).result).results.run.media_history),
    ),
    perCapitaCountry: await refusal(engine.quick({ ...lateModel, controlsPerCapita: [true, true] })),
  };
  // Long rows split by a column and by geo, as the sources of a project take them.
  const long = "date,media,geo,cost\n2026-01-05,A,x,1\n2026-01-05,B,y,2\n2026-01-12,A,x,3\n";
  const { header } = await engine.readCsv(new TextEncoder().encode(long));
  const column = (name) => header.indexOf(name);
  const split = await engine.splitGeos(column("media"), column("geo"), (await engine.readDates(0)).days, (await engine.readNumbers(column("cost"))).values, [["B", "video"]]);

  const out = {
    table,
    ignored_population,
    absent_geos,
    quick: { mode: Array.from(quick.mode), channels: quick.channels },
    chains: run.chains.map((c) => ({ draws: Array.from(c.draws), divergent: c.divergent, step: c.step })),
    results: run.results,
    spans: (await engine.spans(model, run, monthSpans(table))).map(({ span, ...found }) => ({ first: span.first, periods: span.periods, ...found })),
    curves: await engine.periodCurves(model, run, periods, [0, 1, 2]),
    trial: await engine.periodTrial(model, run, periods, [2, 1, 1]),
    reallocation: await engine.reallocate(model, run),
    forecast: await engine.forecast(model, run, { ...plan, noiseSeed: 7 }),
    fits: fits.map((f) => ({ fitted: Array.from(f.fitted), metrics: f.metrics })),
    holdout: { length: holdout.length, rows: holdout.model.kpi.map((row) => row.length) },
    layers: layered(media.results, groups.results, grouping),
    areas: { geos: areas.table.geos, population: areas.table.population, kpi: areas.table.kpi },
    allocated: { absent_geos: allocated.absent_geos, channel: allocated.table.channels[0] },
    country: { geo: [isGeoTable(country), isGeoModel(modelOf(country))], kpi: country.kpi, quick: (await engine.quickResults(modelOf(country))).channels.map((c) => c.name) },
    late,
    split,
    refused: {
      nextMoves: await refusal(engine.nextMoves(model, run, [{ ...plan, seed: 1 }])),
      evaluateEvent: await refusal(engine.evaluateEvent(model, { first: 90, days: 1 }, { seed: 1 })),
      plannedPerGeo: await refusal(engine.forecast(model, run, { ...plan, controls: [new Array(H).fill(15), null] })),
      noPopulation: await refusal(engine.prepareGeo({ ...spec, population: undefined })),
      populationTwice: await refusal(engine.prepareGeo({ ...spec, population: { geos: ["geo_01", "geo_01"], values: [1, 2] } })),
      modelWithoutPopulation: await refusal(engine.quick({ ...model, population: undefined })),
      shortRow: await refusal(engine.quick({ ...model, kpi: model.kpi.map((row, g) => (g === 1 ? row.slice(1) : row)) })),
    },
    T,
  };
  engine.close();
  return out;
};
