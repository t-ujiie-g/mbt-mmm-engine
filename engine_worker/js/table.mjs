// A file read as CSV, its columns and splits, and the tables made from the sources of a project,
// through the engine's exports (docs/dev/FORMATS.md "Engine exports"): the packed layouts written
// and read in one place.
import { GRANULARITIES, INPUT_FLAGS, NATIONAL_ONLY, ROLES, bytes, cursor, f64s } from "./codes.mjs";
import { MAX_I32, Packer, Unpacker, writeBytes } from "./host.mjs";

// The data rows `readCsv` returns as text when it is not told.
export const CSV_PREVIEW_ROWS = 20;

// `preview` as a count of rows an export takes, Infinity being every row.
function rowsShown(preview) {
  if (preview === Infinity) return MAX_I32 - 1;
  if (!Number.isInteger(preview) || preview < 0 || preview >= MAX_I32) throw new RangeError(`preview is a whole number of rows or Infinity, not ${preview}`);
  return preview;
}

// Reads `bytes` (UTF-8) as CSV and keeps it; returns its shape, header and first `preview` rows.
export function readCsv(e, utf8, delimiter = null, preview = CSV_PREVIEW_ROWS) {
  const shownRows = rowsShown(preview);
  writeBytes(e, utf8);
  const [d, rows, columns, skippedLines, paddedRows, trimmedRows] = f64s(e, e.mmm_read_csv(delimiter === null ? 0 : delimiter.codePointAt(0)));
  const u = new Unpacker(bytes(e, e.mmm_csv_rows(0, shownRows + 1)));
  const shown = u.list((row) => row.list((cell) => cell.string()));
  return { delimiter: String.fromCodePoint(d), rows, columns, skippedLines, paddedRows, trimmedRows, header: shown[0], preview: shown.slice(1) };
}

function badCells(r) {
  const badCount = r.one();
  return { badCount, badRows: Array.from(r.take(r.one())) };
}

// Column `column` of the kept file as numbers: NaN for a blank or a bad cell.
export function readNumbers(e, column) {
  const r = cursor(f64s(e, e.mmm_read_numbers(column)));
  return { values: r.take(r.one()), ...badCells(r) };
}

// Forgets the kept file.
export function dropCsv(e) {
  e.mmm_drop_csv();
}

// Column `column` of the kept file as dates.
export function readDates(e, column) {
  const r = cursor(f64s(e, e.mmm_read_dates(column)));
  const n = r.one();
  const kinds = Array.from(r.take(n), (k) => (k === 1 ? "month" : "day"));
  const days = Array.from(r.take(n));
  const bad = badCells(r);
  const g = r.one();
  return { kinds, days, ...bad, granularity: g < 0 ? null : GRANULARITIES[g] };
}

// Appends pairs of a name and the one it is put in.
function packPairs(p, pairs) {
  p.i32(pairs.length);
  for (const [name, target] of pairs) p.string(name).string(target);
  return p;
}

// A refused value as a message shows it: text in quotes, so that "3" is told from 3.
const shownValue = (v) => (typeof v === "string" ? JSON.stringify(v) : String(v));

// `values` as numbers, a blank NaN. Text would become a blank or a number unseen, so it is refused.
function numbers(values, what) {
  return Array.from(values, (v, i) => {
    if (v === null || v === undefined) return NaN;
    if (typeof v !== "number") throw new TypeError(`${what}: value ${i + 1} is ${shownValue(v)}, not a number: read text with readNumbers`);
    return v;
  });
}

// `days` as whole days since 1970-01-01. Milliseconds are past an i32 and would wrap to other days.
function wholeDays(days, what) {
  return Array.from(days, (d, i) => {
    if (!Number.isInteger(d) || Math.abs(d) > MAX_I32) throw new TypeError(`${what}: day ${i + 1} is ${shownValue(d)}, not a number of days since 1970-01-01`);
    return d;
  });
}

const packRows = (days, values, groups, what) => packPairs(new Packer().i32s(wholeDays(days, what)).f64s(numbers(values, what)), groups).bytes();

// The long rows of the kept file split by its column `column`, from their days and values.
export function split(e, column, days, values, groups = []) {
  writeBytes(e, packRows(days, values, groups, "split"));
  const u = new Unpacker(bytes(e, e.mmm_split(column)));
  const names = u.strings();
  const sortedDays = u.i32s();
  return { names, days: sortedDays, series: names.map(() => u.f64s()) };
}

// The geos of column `column` of the kept file in the order they appear, and the index of each data
// row's geo among them: the `geos` of a source of `prepareGeo`.
export function readGeos(e, column) {
  const u = new Unpacker(bytes(e, e.mmm_read_geos(column)));
  return { names: u.strings(), index: u.i32s() };
}

// The long rows of the kept file split by its column `column` and by its geo column `geoColumn`:
// per name its rows, one per day and geo (`geos` as `readGeos` gives them, a blank value NaN).
export function splitGeos(e, column, geoColumn, days, values, groups = []) {
  writeBytes(e, packRows(days, values, groups, "splitGeos"));
  const u = new Unpacker(bytes(e, e.mmm_split_geos(column, geoColumn)));
  const names = u.strings();
  const geos = u.strings();
  return { names, series: names.map(() => ({ days: u.i32s(), geos: { names: geos, index: u.i32s() }, values: u.f64s() })) };
}

// The distinct values of column `column` of the file read last, with the total of `values` over each.
export function splitValues(e, column, values) {
  writeBytes(e, new Packer().f64s(numbers(values, "splitValues")).bytes());
  const u = new Unpacker(bytes(e, e.mmm_split_values(column)));
  const names = u.strings();
  return { names, totals: u.f64s() };
}

export function packSpec(spec) {
  const p = new Packer();
  putSpec(p, spec);
  return p.bytes();
}

// What a channel, a control or the spec leaves out takes its default (FORMATS.md "Data preparation").
function putSpec(p, spec) {
  p.i32(spec.sources.length);
  for (const s of spec.sources) {
    p.string(s.name).u8(ROLES.indexOf(s.role)).u8(GRANULARITIES.indexOf(s.granularity));
    p.i32s(wholeDays(s.days, `the source "${s.name}"`)).f64s(numbers(s.values, `the source "${s.name}"`));
  }
  const channels = spec.channels ?? [];
  p.i32(channels.length);
  for (const c of channels) {
    p.string(c.name).strings(c.spend ?? []).strings(c.media ?? []);
    p.optionString(c.reach).optionString(c.frequency);
    p.string(c.kind ?? "other").flag(c.outcome);
  }
  const controls = spec.controls ?? [];
  p.i32(controls.length);
  for (const c of controls) p.string(c.source).flag(c.mean).flag(c.searchVolume);
  const mediators = spec.mediators ?? [];
  p.i32(mediators.length);
  for (const m of mediators) {
    p.string(m.source).flag(m.movedBy != null);
    if (m.movedBy != null) p.strings(m.movedBy);
  }
  const intervals = spec.intervals ?? [];
  p.i32(intervals.length);
  for (const i of intervals) {
    p.string(i.name).i32(i.ranges.length);
    for (const { first, last } of i.ranges) wholeDays([first, last], `the interval "${i.name}"`).forEach((day) => p.i32(day));
  }
  p.flag(spec.kpiOutcome === true);
  p.flag(spec.daily === true);
}

// `index` as places in a list of geos: any other number would be packed as one of them.
function geoIndices(index, what) {
  return Array.from(index, (g, i) => {
    if (!Number.isInteger(g) || g < 0 || g > MAX_I32) throw new TypeError(`${what}: the geo of row ${i + 1} is ${shownValue(g)}, not a place in its names`);
    return g;
  });
}

// The packed input of mmm_prepare_geo: `packSpec`'s, then the `geos` of each source (null for a file
// without a geo column), the population table, the pairs of `groups` and `country`.
export function packGeoSpec(spec) {
  const p = new Packer();
  putSpec(p, spec);
  for (const { name, geos } of spec.sources) {
    p.flag(geos != null);
    if (geos != null) p.strings(geos.names).i32s(geoIndices(geos.index, `the source "${name}"`));
  }
  const { geos, values } = spec.population ?? { geos: [], values: [] };
  p.strings(geos).f64s(numbers(values, "the population"));
  packPairs(p, spec.groups ?? []);
  p.flag(spec.country === true);
  return p.bytes();
}

export function unpackPrepared(bytesOf) {
  const u = new Unpacker(bytesOf);
  const table = takePrepared(u);
  checkEnd(u);
  return table;
}

function checkEnd(u) {
  if (!u.atEnd) throw new Error("engine: the prepared table is longer than its layout");
}

function takePrepared(u) {
  return {
    period: GRANULARITIES[u.u8()],
    periodsPerYear: u.f64(),
    starts: u.i32s(),
    kpi: u.f64s(),
    recorded: u.list((r) => r.flag()),
    gaps: u.list((g) => ({ first: g.i32(), last: g.i32() })),
    channels: u.list((c) => ({
      name: c.string(),
      variable: c.u8() === 1 ? "reach_frequency" : "media",
      effect: c.u8() === 1 ? "share" : "roi",
      spend: c.f64s(),
      media: c.f64s(),
      mediaHistory: c.f64s(),
      ...(c.flag() ? { frequency: c.f64s(), frequencyHistory: c.f64s() } : { frequency: null, frequencyHistory: null }),
      flags: c.list((f) => {
        const flag = INPUT_FLAGS[f.u8()];
        if (flag === undefined) throw new Error("engine: an unknown flag in the prepared table");
        return flag;
      }),
      deliveryWithoutSpend: c.i32s(),
      spendWithoutDelivery: c.i32s(),
    })),
    controls: u.list((c) => ({ name: c.string(), values: c.f64s() })),
    mediators: u.list((m) => ({ name: m.string(), values: m.f64s(), history: m.f64s(), movedBy: m.strings() })),
    leftOut: u.strings(),
    droppedDays: u.list((d) => ({ source: d.string(), days: d.i32() })),
    spread: u.strings(),
    overlapDays: u.list((o) => ({ channel: o.string(), role: ROLES[o.u8()], days: o.i32() })),
  };
}

// The packed output of mmm_prepare_geo. In the table of a geo model the KPI is one row per geo, and
// every other series one row per geo or, when national, one series: as `build` takes them.
function unpackPreparedGeo(bytesOf) {
  const u = new Unpacker(bytesOf);
  const head = {
    geos: u.strings(),
    population: u.f64s(),
    ignoredPopulation: u.strings(),
    ignoredPopulationCount: u.i32(),
    absentGeos: u.list((a) => ({ source: a.string(), geos: a.strings() })),
  };
  const nationalOnly = u.i32s();
  const table = takePrepared(u);
  checkEnd(u);
  if (head.geos.length === 0) return { ...head, table };
  const rows = (series, national) => {
    if (series === null || national) return series;
    const n = series.length / head.geos.length;
    return head.geos.map((_, g) => series.slice(g * n, (g + 1) * n));
  };
  return {
    ...head,
    table: {
      ...table,
      kpi: rows(table.kpi, false),
      channels: table.channels.map((c, i) => {
        const national = nationalOnly.includes(i);
        return {
          ...c,
          spend: rows(c.spend, national),
          media: rows(c.media, national),
          mediaHistory: rows(c.mediaHistory, national),
          frequency: rows(c.frequency, national),
          frequencyHistory: rows(c.frequencyHistory, national),
          flags: national ? [...c.flags, NATIONAL_ONLY] : c.flags,
        };
      }),
      controls: table.controls.map((c) => ({ ...c, values: rows(c.values, c.values.length === table.starts.length) })),
      mediators: table.mediators.map((m) => {
        const national = m.values.length === table.starts.length;
        return { ...m, values: rows(m.values, national), history: rows(m.history, national) };
      }),
    },
  };
}

// The model's table from the sources of a project (FORMATS.md "Data preparation").
export function prepare(e, spec) {
  writeBytes(e, packSpec(spec));
  return unpackPrepared(bytes(e, e.mmm_prepare()));
}

// The table of a project with a geo column, that of a geo model or, for `country` or a single geo, the
// national one with no `geos` (FORMATS.md "Geography").
export function prepareGeo(e, spec) {
  writeBytes(e, packGeoSpec(spec));
  const found = unpackPreparedGeo(bytes(e, e.mmm_prepare_geo()));
  // The controls of the project come first in the table, in its order; the declared periods follow.
  if (found.geos.length > 0) found.table.controls.forEach((c, k) => (c.mean = spec.controls?.[k]?.mean ?? false));
  return found;
}
