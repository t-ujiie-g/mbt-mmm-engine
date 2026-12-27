// What the pages of the browser scripts share: files read into a table through the API of mbt-mmm.

// A channel of spend; a page changes the fields that differ.
export const channelOf = (name) => ({ name, spend: [name], media: [], reach: null, frequency: null, kind: "other", outcome: false });

// The sources of a file by the role of each column, with the geo of each row when it has the column.
export async function sourcesOf(engine, bytes, roles) {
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
export async function populationOf(engine, bytes) {
  await engine.readCsv(Uint8Array.from(bytes));
  const { names, index } = await engine.readGeos(0);
  return { geos: index.map((i) => names[i]), values: (await engine.readNumbers(1)).values };
}

// A weekly file of a date, the KPI, channels of spend and one control, as its table.
export async function nationalTable(engine, bytes) {
  const file = await engine.readCsv(Uint8Array.from(bytes));
  const { days, granularity } = await engine.readDates(0);
  const channels = file.header.slice(2, -1);
  const roles = ["kpi", ...channels.map(() => "spend"), "control"];
  const sources = [];
  for (const [i, role] of roles.entries()) {
    sources.push({ name: file.header[i + 1], role, granularity, days, values: Array.from((await engine.readNumbers(i + 1)).values) });
  }
  const table = await engine.prepare({
    sources,
    channels: channels.map(channelOf),
    controls: [{ source: file.header.at(-1), mean: false, searchVolume: false }],
    intervals: [],
  });
  return { file, granularity, table };
}
